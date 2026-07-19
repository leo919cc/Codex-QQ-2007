#!/bin/bash

set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd -P)/common-macos.sh"

REQUIRE_LIVE="false"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --require-live) REQUIRE_LIVE="true"; shift ;;
    *) fail "Unknown doctor argument: $1" ;;
  esac
done

discover_codex_app
require_macos_runtime
ensure_state_root
[ -f "$CONFIG_PATH" ] || fail "Codex config is missing."
for required in \
  "$PROJECT_ROOT/assets/dream-skin.css" \
  "$PROJECT_ROOT/assets/renderer-inject.js" \
  "$PROJECT_ROOT/assets/theme.json" \
  "$PROJECT_ROOT/scripts/cdp-pipe.mjs" \
  "$PROJECT_ROOT/scripts/pipe-controller.mjs" \
  "$PROJECT_ROOT/scripts/injector.mjs"; do
  [ -s "$required" ] && [ ! -L "$required" ] || fail "A required engine file is missing or unsafe."
done

PAYLOAD_JSON="$("$NODE" "$INJECTOR" --check-payload --theme-dir "$THEME_DIR")"
LIVE="false"
pipe_session_is_active && LIVE="true"
[ "$REQUIRE_LIVE" = "false" ] || [ "$LIVE" = "true" ] \
  || fail "No verified private-pipe Dream Skin session is active."

"$NODE" -e '
  const payload = JSON.parse(process.argv[1]);
  console.log(JSON.stringify({
    pass: true,
    product: "Codex Dream Skin Studio",
    version: process.argv[2],
    platform: `darwin-${process.argv[3]}`,
    codexVersion: process.argv[4],
    codexTeamId: process.argv[5],
    nodeVersion: process.argv[6],
    officialAppSignatureValid: true,
    modifiesAppAsar: false,
    transport: "pipe",
    live: process.argv[7] === "true",
    theme: {
      valid: payload.pass === true,
      imageBytes: payload.imageBytes,
      payloadBytes: payload.payloadBytes,
    },
  }, null, 2));
' "$PAYLOAD_JSON" "$SKIN_VERSION" "$(/usr/bin/uname -m)" "$CODEX_VERSION" \
  "$CODEX_TEAM_ID" "$NODE_VERSION" "$LIVE"
