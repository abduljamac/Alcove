#!/bin/bash
# Installs the latest Alcove release for the current user. No sudo.
#   curl -fsSL https://raw.githubusercontent.com/abduljamac/Alcove/main/install.sh | bash
set -euo pipefail

fail() {
  echo "Alcove: $1" >&2
  exit 1
}

main() {
  local base="${ALCOVE_RELEASE_URL:-https://github.com/abduljamac/Alcove/releases/latest/download}"
  local dest="${ALCOVE_DEST:-$HOME/Applications}"
  local app="$dest/Alcove.app"
  local tool="$app/Contents/MacOS/alcove"
  local work old=""

  [ "$(uname -s)" = Darwin ] || fail "macOS only."
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || fail "macOS 14 or later is required."
  # Replacing a running copy would end its Spaces without warning.
  if pgrep -x AlcoveApp >/dev/null; then
    fail "quit Alcove first, then run this again."
  fi

  # macOS clears its temporary folder by itself.
  work="$(mktemp -d)"
  echo "Downloading Alcove…"
  curl -fsSL "$base/Alcove.zip" -o "$work/Alcove.zip" ||
    fail "download failed. See https://github.com/abduljamac/Alcove/releases"
  curl -fsSL "$base/Alcove.zip.sha256" -o "$work/Alcove.zip.sha256" || fail "the checksum is missing."
  (cd "$work" && shasum -a 256 -c Alcove.zip.sha256 >/dev/null 2>&1) ||
    fail "the checksum did not match. Nothing was installed."
  ditto -xk "$work/Alcove.zip" "$work/new"
  codesign --verify --strict "$work/new/Alcove.app" || fail "the app is damaged. Nothing was installed."

  mkdir -p "$dest"
  if [ -d "$app" ]; then
    old="$work/previous.app"
    mv "$app" "$old" || fail "could not replace the old copy."
  fi
  if ! mv "$work/new/Alcove.app" "$app"; then
    if [ -n "$old" ]; then mv "$old" "$app"; fi
    fail "could not write to $dest."
  fi

  echo "Installed $app"
  echo
  echo "Connect Claude Code:"
  echo "  claude mcp add alcove -- \"$tool\" mcp"
  echo "Any other MCP client:"
  echo "  \"$tool\" config"
  if [ -z "${ALCOVE_NO_OPEN:-}" ]; then open "$app"; fi
}

# Runs only once the whole script has arrived.
main "$@"
