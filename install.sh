#!/bin/bash
# Installs the latest alcove release for the current user. No sudo.
#   curl -fsSL https://raw.githubusercontent.com/abduljamac/alcove/main/install.sh | bash
set -euo pipefail

# Releases are signed with this certificate and no other. Scripts/signing.sh keeps it up to date.
readonly SIGNED_BY='=identifier "com.abduljamac.alcove" and certificate leaf = H"0000000000000000000000000000000000000000"'

fail() {
  echo "alcove: $1" >&2
  exit 1
}

main() {
  local base="${ALCOVE_RELEASE_URL:-https://github.com/abduljamac/alcove/releases/latest/download}"
  local dest="${ALCOVE_DEST:-$HOME/Applications}"
  local app="$dest/alcove.app"
  local tool="$app/Contents/MacOS/alcove"
  local work old=""

  [ "$(uname -s)" = Darwin ] || fail "macOS only."
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || fail "macOS 14 or later is required."
  # Replacing a running copy would end its Spaces without warning.
  if pgrep -u "$(id -u)" -x AlcoveApp >/dev/null; then
    fail "quit alcove first, then run this again."
  fi

  # macOS clears its temporary folder by itself.
  work="$(mktemp -d)"
  echo "Downloading alcove…"
  curl -fsSL "$base/alcove.zip" -o "$work/alcove.zip" ||
    fail "download failed. See https://github.com/abduljamac/alcove/releases"
  curl -fsSL "$base/alcove.zip.sha256" -o "$work/alcove.zip.sha256" || fail "the checksum is missing."
  (cd "$work" && shasum -a 256 -c alcove.zip.sha256 >/dev/null 2>&1) ||
    fail "the checksum did not match. Nothing was installed."
  ditto -xk "$work/alcove.zip" "$work/new"
  codesign --verify --strict "$work/new/alcove.app" || fail "the app is damaged. Nothing was installed."
  # A copy you built yourself, which make install points to, has no certificate.
  if [ -z "${ALCOVE_RELEASE_URL:-}" ]; then
    codesign --verify --strict -R "$SIGNED_BY" "$work/new/alcove.app" 2>/dev/null ||
      fail "this download was not signed by alcove. Nothing was installed."
  fi

  # Up to 0.2.0 the app's id had a capital letter. Its permissions do not carry over, but would stay in the list.
  if [ "$(defaults read "$app/Contents/Info" CFBundleIdentifier 2>/dev/null)" = com.abduljamac.Alcove ]; then
    for name in Accessibility ScreenCapture; do
      tccutil reset "$name" com.abduljamac.Alcove >/dev/null 2>&1 || true
    done
  fi
  mkdir -p "$dest"
  if [ -d "$app" ]; then
    old="$work/previous.app"
    mv "$app" "$old" || fail "could not replace the old copy."
  fi
  if ! mv "$work/new/alcove.app" "$app"; then
    if [ -n "$old" ]; then mv "$old" "$app"; fi
    fail "could not write to $dest."
  fi

  echo "Installed $app"
  echo
  echo "Connect Claude Code:"
  echo "  claude mcp add alcove -- \"$tool\" mcp"
  echo "Connect Codex:"
  echo "  codex mcp add alcove -- \"$tool\" mcp"
  echo "Any other MCP client:"
  echo "  \"$tool\" config"
  if [ -z "${ALCOVE_NO_OPEN:-}" ]; then open "$app"; fi
}

# Runs only once the whole script has arrived.
main "$@"
