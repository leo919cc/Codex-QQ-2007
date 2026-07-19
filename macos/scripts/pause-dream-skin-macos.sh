#!/bin/bash

# Pause is a clean transport transition: shut down the controller and its
# direct Codex child, then reopen Codex normally without any debugging flags.

set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd -P)/common-macos.sh"

[ "$#" -eq 0 ] || fail "Pause does not accept arguments."
discover_codex_app
require_macos_runtime
ensure_state_root
acquire_operation_lock
trap 'release_operation_lock' EXIT

WAS_MANAGED="false"
recorded_session_was_managed && WAS_MANAGED="true"
if [ -f "$STATE_PATH" ]; then
  stop_recorded_controller \
    || fail "The recorded controller could not be stopped safely; pause state was not written."
fi
if [ "$WAS_MANAGED" = "true" ] && codex_is_running; then stop_codex true; fi
write_paused_state

if [ "$WAS_MANAGED" = "true" ]; then
  launch_codex_normally
  printf 'Codex Dream Skin paused; Codex restarted normally without a debugging interface.\n'
else
  printf 'Codex Dream Skin is paused; any ordinary Codex session was left unchanged.\n'
fi
