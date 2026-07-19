#!/bin/bash

# Fast SwiftBar status: local state and exact process identity only. No Node,
# codesign, network, renderer metadata, or theme/profile text.

set +e
set -u

SHORT="false"
JSON="false"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --short) SHORT="true"; shift ;;
    --json) JSON="true"; shift ;;
    --deep) shift ;; # Compatibility: pipe identity is already the deepest safe probe.
    *) printf 'Unknown status argument: %s\n' "$1" >&2; exit 1 ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
STATE_ROOT="$HOME/Library/Application Support/CodexDreamSkinStudio"
STATE_PATH="$STATE_ROOT/state.json"
PIPE_CONTROLLER="$SCRIPT_DIR/pipe-controller.mjs"
SESSION="off"
TRANSPORT="pipe"
CONTROLLER_ALIVE="false"
PIPE_OK="false"
VERIFIED="false"
CODEX_RUNNING="false"
THEME_CONFIGURED="false"

read_json_field() {
  [ -f "$1" ] && [ ! -L "$1" ] || return 0
  /usr/bin/sed -n \
    -e 's/.*"'"$2"'"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
    -e 's/.*"'"$2"'"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' \
    -e 's/.*"'"$2"'"[[:space:]]*:[[:space:]]*\(true\|false\).*/\1/p' \
    "$1" 2>/dev/null | /usr/bin/head -n1
}

controller_identity_matches() {
  local pid="$1" expected_start="$2" expected_node="$3" expected_controller="$4" token="$5"
  local command_line actual_start
  case "$pid" in ''|0|*[!0-9]*) return 1 ;; esac
  [ -n "$expected_start" ] && [ "$expected_controller" = "$PIPE_CONTROLLER" ] || return 1
  case "$expected_node" in
    /Applications/ChatGPT.app/Contents/Resources/cua_node/bin/node|\
    /Applications/Codex.app/Contents/Resources/cua_node/bin/node|\
    "$HOME/Applications/ChatGPT.app/Contents/Resources/cua_node/bin/node"|\
    "$HOME/Applications/Codex.app/Contents/Resources/cua_node/bin/node") ;;
    *) return 1 ;;
  esac
  case "$token" in ''|*[!a-f0-9]*) return 1 ;; esac
  [ "${#token}" -ge 32 ] && [ "${#token}" -le 128 ] || return 1
  /bin/kill -0 "$pid" 2>/dev/null || return 1
  command_line="$(/bin/ps -p "$pid" -o command= 2>/dev/null || true)"
  case "$command_line" in "$expected_node $expected_controller "*) ;; *) return 1 ;; esac
  case " $command_line " in *" --instance-token $token "*) ;; *) return 1 ;; esac
  actual_start="$(/bin/ps -p "$pid" -o lstart= 2>/dev/null | /usr/bin/awk '{$1=$1; print}')"
  [ -n "$actual_start" ] && [ "$actual_start" = "$expected_start" ]
}

if /usr/bin/pgrep -x ChatGPT >/dev/null 2>&1 || /usr/bin/pgrep -x Codex >/dev/null 2>&1; then
  CODEX_RUNNING="true"
fi
[ -f "$STATE_ROOT/theme/theme.json" ] && [ ! -L "$STATE_ROOT/theme/theme.json" ] \
  && THEME_CONFIGURED="true"

STATE_SAFE="false"
if [ -f "$STATE_PATH" ] && [ ! -L "$STATE_PATH" ] \
  && [ "$(/usr/bin/stat -f '%u' "$STATE_PATH" 2>/dev/null)" = "$(/usr/bin/id -u)" ] \
  && [ "$(/usr/bin/stat -f '%z' "$STATE_PATH" 2>/dev/null)" -le 65536 ] 2>/dev/null; then
  STATE_SAFE="true"
fi
if [ "$STATE_SAFE" = "true" ]; then
  state_mode="$(/usr/bin/stat -f '%Lp' "$STATE_PATH" 2>/dev/null)"
  case "$state_mode" in 600|400) ;; *) STATE_SAFE="false" ;; esac
fi
if [ "$STATE_SAFE" = "true" ]; then
  schema="$(read_json_field "$STATE_PATH" schemaVersion)"
  transport="$(read_json_field "$STATE_PATH" transport)"
  SESSION="$(read_json_field "$STATE_PATH" session)"
  VERIFIED="$(read_json_field "$STATE_PATH" verificationPass)"
  pid="$(read_json_field "$STATE_PATH" controllerPid)"
  started="$(read_json_field "$STATE_PATH" controllerStartedAt)"
  node="$(read_json_field "$STATE_PATH" nodePath)"
  controller="$(read_json_field "$STATE_PATH" controllerPath)"
  token="$(read_json_field "$STATE_PATH" instanceToken)"
  if [ "$schema" = "5" ] && [ "$transport" = "pipe" ]; then
    TRANSPORT="pipe"
    if controller_identity_matches "$pid" "$started" "$node" "$controller" "$token"; then
      CONTROLLER_ALIVE="true"
      if [ "$SESSION" = "active" ] && [ "$VERIFIED" = "true" ]; then PIPE_OK="true"; fi
    elif [ "$SESSION" != "paused" ] && [ "$SESSION" != "stopped" ] && [ "$SESSION" != "failed" ]; then
      SESSION="stale"
    fi
  else
    SESSION="unknown"
  fi
fi
case "$SESSION" in active|paused|starting|stopped|failed|stale|unknown|off) ;; *) SESSION="unknown" ;; esac

label="Skin 关"
case "$SESSION" in
  active) [ "$PIPE_OK" = "true" ] && label="Skin ON" || label="Skin ?" ;;
  paused) label="Skin 暂停" ;;
  stale|unknown|failed) label="Skin ?" ;;
esac

if [ "$SHORT" = "true" ]; then printf '%s\n' "$label"; exit 0; fi

if [ "$JSON" = "true" ]; then
  bool() { [ "$1" = "true" ] && printf true || printf false; }
  printf '{"session":"%s","transport":"pipe","controllerAlive":%s,"pipeOk":%s,"verificationPass":%s,"codexRunning":%s,"themeConfigured":%s}\n' \
    "$SESSION" "$(bool "$CONTROLLER_ALIVE")" "$(bool "$PIPE_OK")" "$(bool "$VERIFIED")" \
    "$(bool "$CODEX_RUNNING")" "$(bool "$THEME_CONFIGURED")"
  exit 0
fi

printf 'session=%s\n' "$SESSION"
printf 'transport=pipe\n'
printf 'controller=%s\n' "$CONTROLLER_ALIVE"
printf 'pipe=%s\n' "$PIPE_OK"
printf 'codex=%s\n' "$CODEX_RUNNING"
printf 'theme=%s\n' "$([ "$THEME_CONFIGURED" = "true" ] && printf configured || printf '')"
