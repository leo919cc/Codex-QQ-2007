#!/bin/bash

set -Eeuo pipefail
. "$(cd "$(dirname "$0")" && pwd -P)/common-macos.sh"

record_start_error() {
  local code="$1" line="$2"
  trap - ERR
  set +e
  case "$code" in ''|*[!0-9]*) code="1" ;; esac
  case "$line" in ''|*[!0-9]*) line="0" ;; esac
  write_start_error_log "$code" "$line" \
    || printf 'Codex Dream Skin Studio: unsafe start failure log was not modified.\n' >&2
  printf 'Codex Dream Skin Studio: start failed at line %s (exit %s).\n' "$line" "$code" >&2
}
trap 'code=$?; record_start_error "$code" "$LINENO"' ERR

RESTART_EXISTING="false"
PROMPT_RESTART="false"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --restart-existing) RESTART_EXISTING="true"; shift ;;
    --prompt-restart) PROMPT_RESTART="true"; shift ;;
    *) fail "Unknown start argument: $1" ;;
  esac
done

discover_codex_app
require_macos_runtime
ensure_state_root
acquire_operation_lock
trap 'release_operation_lock' EXIT
[ -d "$THEME_DIR" ] && [ ! -L "$THEME_DIR" ] || fail "The active theme directory is missing or unsafe."
[ -f "$THEME_DIR/theme.json" ] && [ ! -L "$THEME_DIR/theme.json" ] \
  || fail "No safe active theme is configured. Run the installer first."
"$NODE" "$INJECTOR" --check-payload --theme-dir "$THEME_DIR" >/dev/null

if pipe_session_is_active; then
  /usr/bin/open "$CODEX_BUNDLE" >/dev/null 2>&1 || true
  printf 'Codex Dream Skin Studio %s is active over a private CDP pipe.\n' "$SKIN_VERSION"
  exit 0
fi

if codex_is_running && [ "$RESTART_EXISTING" = "false" ]; then
  if [ "$PROMPT_RESTART" = "true" ]; then
    /usr/bin/osascript <<'APPLESCRIPT' >/dev/null \
      || fail "Theme launch was cancelled."
display dialog "Codex 需要安全重启一次才能启用 Dream Skin。" buttons {"取消", "重启并应用"} default button "重启并应用" with title "Codex Dream Skin Studio"
APPLESCRIPT
    RESTART_EXISTING="true"
  else
    fail "Codex is already running normally. Close it first or pass --restart-existing."
  fi
fi

if [ -f "$STATE_PATH" ]; then
  stop_recorded_controller \
    || fail "The recorded controller could not be stopped safely; state was preserved."
fi
if codex_is_running; then
  [ "$RESTART_EXISTING" = "true" ] || fail "Codex must be closed before starting the private pipe session."
  stop_codex true
fi
/bin/rm -f "$STATE_PATH"
release_codex_launchd_job

INSTANCE_TOKEN="$(generate_controller_token)"
CONTROLLER_PID="$(launch_pipe_controller "$INSTANCE_TOKEN")"
CONTROLLER_STARTED_AT=""
for _ in 1 2 3 4 5; do
  CONTROLLER_STARTED_AT="$(process_started_at "$CONTROLLER_PID")"
  [ -n "$CONTROLLER_STARTED_AT" ] && break
  /bin/sleep 0.05
done
if ! wait_for_controller_active "$CONTROLLER_PID" "$INSTANCE_TOKEN"; then
  if [ -f "$STATE_PATH" ]; then
    stop_recorded_controller 2>/dev/null || true
  fi
  if /bin/kill -0 "$CONTROLLER_PID" 2>/dev/null && [ -n "$CONTROLLER_STARTED_AT" ]; then
    stop_identity_bound_process controller "$CONTROLLER_PID" "$CONTROLLER_STARTED_AT" \
      "$NODE" "$PIPE_CONTROLLER" "$INSTANCE_TOKEN" 2>/dev/null || true
  fi
  codex_is_running && stop_codex true
  fail "Private pipe startup or skin verification failed. Codex was not left in debug mode."
fi

/usr/bin/open "$CODEX_BUNDLE" >/dev/null 2>&1 || true
printf 'Codex Dream Skin Studio %s is active over a private CDP pipe.\n' "$SKIN_VERSION"
