#!/bin/bash

set -euo pipefail
umask 077

# A valid signature on the bundled Node binary does not make inherited Node or
# dynamic-loader hooks safe. Clear every execution/redirection hook before the
# first bundled-Node invocation; child processes inherit this sanitized base.
unset NODE_OPTIONS NODE_PATH ELECTRON_RUN_AS_NODE
unset NODE_REDIRECT_WARNINGS NODE_V8_COVERAGE
unset DYLD_INSERT_LIBRARIES DYLD_LIBRARY_PATH DYLD_FRAMEWORK_PATH
unset DYLD_FALLBACK_LIBRARY_PATH DYLD_FALLBACK_FRAMEWORK_PATH
unset LD_PRELOAD LD_LIBRARY_PATH
unset OPENSSL_CONF OPENSSL_MODULES OPENSSL_ENGINES

if [ -z "${HOME:-}" ]; then
  CURRENT_USER="$(/usr/bin/id -un)"
  HOME="$(/usr/bin/dscl . -read "/Users/$CURRENT_USER" NFSHomeDirectory 2>/dev/null | /usr/bin/awk '{print $2}')"
  [ -n "$HOME" ] || { printf 'Codex Dream Skin Studio: could not resolve the current macOS home directory.\n' >&2; exit 1; }
  export HOME
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
INJECTOR="$SCRIPT_DIR/injector.mjs"
PIPE_CONTROLLER="$SCRIPT_DIR/pipe-controller.mjs"
INSTALL_ROOT="$HOME/.codex/codex-dream-skin-studio"
STATE_ROOT="$HOME/Library/Application Support/CodexDreamSkinStudio"
STATE_PATH="$STATE_ROOT/state.json"
THEME_BACKUP_PATH="$STATE_ROOT/theme-backup.json"
THEME_DIR="$STATE_ROOT/theme"
PRIOR_SWIFTBAR_PLUGIN_PATH="$STATE_ROOT/swiftbar-plugin-directory.json"
CONFIG_PATH="$HOME/.codex/config.toml"
APP_LOG="$STATE_ROOT/codex-launch.log"
APP_ERROR_LOG="$STATE_ROOT/codex-launch-error.log"
START_ERROR_LOG="$STATE_ROOT/start-error.log"
CODEX_APP_JOB_LABEL="com.openai.codex-dream-skin-studio.app"
INJECTOR_JOB_LABEL="com.openai.codex-dream-skin-studio.injector"
EXPECTED_CODEX_TEAM_ID="2DC432GLL2"
SKIN_VERSION="1.8.0"
OPERATION_LOCK_DIR="$STATE_ROOT/.operation-lock"
OPERATION_LOCK_HELD="false"

fail() {
  local message="$*"
  printf 'Codex Dream Skin Studio: %s\n' "$message" >&2
  exit 1
}

write_start_error_log() {
  local code="$1" line="$2" mode temp timestamp
  case "$code" in ''|*[!0-9]*) code="1" ;; esac
  case "$line" in ''|*[!0-9]*) line="0" ;; esac
  ensure_state_root

  # Never open or append through the destination path. An existing log must
  # already be a private, owned regular file; the replacement is built beside
  # it and renamed over the final basename on the same filesystem.
  if [ -e "$START_ERROR_LOG" ] || [ -L "$START_ERROR_LOG" ]; then
    [ -f "$START_ERROR_LOG" ] && [ ! -L "$START_ERROR_LOG" ] \
      && [ "$(/usr/bin/stat -f '%u' "$START_ERROR_LOG" 2>/dev/null)" = "$(/usr/bin/id -u)" ] \
      || return 1
    mode="$(/usr/bin/stat -f '%Lp' "$START_ERROR_LOG" 2>/dev/null)"
    case "$mode" in 600|400) ;; *) return 1 ;; esac
  fi

  temp="$(/usr/bin/mktemp "$STATE_ROOT/.start-error.XXXXXX")" || return 1
  [ -f "$temp" ] && [ ! -L "$temp" ] || { /bin/rm -f "$temp"; return 1; }
  /bin/chmod 600 "$temp" || { /bin/rm -f "$temp"; return 1; }
  timestamp="$(/bin/date -u '+%Y-%m-%dT%H:%M:%SZ')"
  /usr/bin/printf '%s operation_failed exit=%s line=%s\n' \
    "$timestamp" "$code" "$line" > "$temp" \
    || { /bin/rm -f "$temp"; return 1; }
  /bin/chmod 600 "$temp" || { /bin/rm -f "$temp"; return 1; }
  /bin/mv -f "$temp" "$START_ERROR_LOG" \
    || { /bin/rm -f "$temp"; return 1; }
  [ -f "$START_ERROR_LOG" ] && [ ! -L "$START_ERROR_LOG" ] \
    && [ "$(/usr/bin/stat -f '%u' "$START_ERROR_LOG" 2>/dev/null)" = "$(/usr/bin/id -u)" ] \
    && [ "$(/usr/bin/stat -f '%Lp' "$START_ERROR_LOG" 2>/dev/null)" = "600" ]
}

notify_user() {
  local message="$*"
  /usr/bin/osascript - "$message" <<'APPLESCRIPT' >/dev/null 2>&1 || true
on run argv
  display notification (item 1 of argv) with title "Codex Dream Skin"
end run
APPLESCRIPT
}

alert_user() {
  local message="$*"
  /usr/bin/osascript - "$message" <<'APPLESCRIPT' >/dev/null 2>&1 || true
on run argv
  display alert "Codex Dream Skin" message (item 1 of argv)
end run
APPLESCRIPT
}

require_canonical_directory() {
  local directory="$1" label="$2"
  [ -d "$directory" ] && [ ! -L "$directory" ] \
    && [ "$(cd "$directory" && pwd -P)" = "$directory" ] \
    || fail "$label must be a canonical directory without symlinks: $directory"
}

ensure_state_root() {
  require_canonical_directory "$HOME" "The home directory"
  local library_root="$HOME/Library"
  local support_root="$library_root/Application Support"
  [ ! -L "$library_root" ] || fail "The Library directory must not be a symlink."
  /bin/mkdir -p "$library_root"
  require_canonical_directory "$library_root" "The Library directory"
  [ ! -L "$support_root" ] || fail "The Application Support directory must not be a symlink."
  /bin/mkdir -p "$support_root"
  require_canonical_directory "$support_root" "The Application Support directory"
  [ ! -L "$STATE_ROOT" ] || fail "The private state path must not be a symlink: $STATE_ROOT"
  /bin/mkdir "$STATE_ROOT" 2>/dev/null || [ -d "$STATE_ROOT" ] \
    || fail "Could not create the private state directory."
  require_canonical_directory "$STATE_ROOT" "The private state path"
  [ ! -L "$STATE_PATH" ] || fail "The state file must not be a symlink."
  [ ! -L "$THEME_DIR" ] || fail "The active theme directory must not be a symlink."
  /bin/chmod 700 "$STATE_ROOT"
}

remove_exact_owned_tree() {
  local target="$1" expected="$2" expected_parent="$3" parent
  [ "$target" = "$expected" ] || fail "Refusing broad cleanup outside the exact install paths."
  case "$target" in "$HOME/"*) ;; *) fail "Refusing cleanup outside the current home directory." ;; esac
  require_canonical_directory "$HOME" "The home directory"
  parent="$(/usr/bin/dirname "$target")"
  [ "$parent" = "$expected_parent" ] \
    || fail "Refusing cleanup through an unexpected parent directory."
  if [ ! -e "$parent" ]; then
    [ ! -e "$target" ] && [ ! -L "$target" ] && return 0
    fail "Cleanup parent directory is missing."
  fi
  require_canonical_directory "$parent" "The cleanup parent directory"
  if [ -L "$target" ]; then
    /bin/rm -f "$target"
    return 0
  fi
  [ ! -e "$target" ] && return 0
  [ -d "$target" ] && [ "$(cd "$target" && pwd -P)" = "$target" ] \
    || fail "Refusing cleanup of a non-canonical owned directory."
  /bin/rm -rf "$target"
}

acquire_operation_lock() {
  ensure_state_root
  local owner="$OPERATION_LOCK_DIR/owner" attempt pid started actual entries saved_token new_token
  started="$(process_started_at "$$")"
  [ -n "$started" ] || fail "Could not establish the lifecycle operation identity."
  for attempt in 1 2 3; do
    if /bin/mkdir "$OPERATION_LOCK_DIR" 2>/dev/null; then
      /bin/chmod 700 "$OPERATION_LOCK_DIR"
      new_token="$(/usr/bin/uuidgen | /usr/bin/tr -d '-' | /usr/bin/tr '[:upper:]' '[:lower:]')"
      [[ "$new_token" =~ ^[a-f0-9]{32}$ ]] || fail "Could not generate the lifecycle lock token."
      DREAM_SKIN_LOCK_TOKEN="$new_token"
      export DREAM_SKIN_LOCK_TOKEN
      /usr/bin/printf '%s\n%s\n%s\n' "$$" "$started" "$new_token" > "$owner"
      /bin/chmod 600 "$owner"
      OPERATION_LOCK_HELD="true"
      return 0
    fi
    [ -d "$OPERATION_LOCK_DIR" ] && [ ! -L "$OPERATION_LOCK_DIR" ] \
      && [ "$(cd "$OPERATION_LOCK_DIR" && pwd -P)" = "$OPERATION_LOCK_DIR" ] \
      || fail "The lifecycle operation lock is unsafe."
    if [ -f "$owner" ] && [ ! -L "$owner" ] \
      && [ "$(/usr/bin/stat -f '%z' "$owner" 2>/dev/null)" -le 1024 ] 2>/dev/null; then
      pid="$(/usr/bin/sed -n '1p' "$owner")"
      actual="$(/usr/bin/sed -n '2p' "$owner")"
      saved_token="$(/usr/bin/sed -n '3p' "$owner")"
      if [ "$pid" = "$$" ] && [ "$actual" = "$started" ]; then
        OPERATION_LOCK_HELD="true"
        return 0
      fi
      if [[ "$pid" =~ ^[1-9][0-9]*$ ]] && /bin/kill -0 "$pid" 2>/dev/null \
        && [ "$(process_started_at "$pid")" = "$actual" ]; then
        if [ "$pid" = "$PPID" ] && [ -n "${DREAM_SKIN_LOCK_TOKEN:-}" ] \
          && [ "$saved_token" = "$DREAM_SKIN_LOCK_TOKEN" ] \
          && [[ "$saved_token" =~ ^[a-f0-9]{32}$ ]]; then
          OPERATION_LOCK_HELD="borrowed"
          return 0
        fi
        fail "Another Codex Dream Skin lifecycle operation is already running."
      fi
    elif [ "$attempt" -lt 3 ]; then
      /bin/sleep 0.05
      continue
    fi
    entries="$(/usr/bin/find "$OPERATION_LOCK_DIR" -mindepth 1 -maxdepth 1 -print \
      | /usr/bin/wc -l | /usr/bin/tr -d ' ')"
    [ "$entries" -le 1 ] && { [ "$entries" -eq 0 ] || { [ -f "$owner" ] && [ ! -L "$owner" ]; }; } \
      || fail "The stale lifecycle lock contains unexpected files."
    /bin/rm -f "$owner"
    /bin/rmdir "$OPERATION_LOCK_DIR" 2>/dev/null \
      || fail "Could not safely recover the stale lifecycle operation lock."
  done
  fail "Could not acquire the lifecycle operation lock."
}

release_operation_lock() {
  if [ "$OPERATION_LOCK_HELD" = "borrowed" ]; then
    OPERATION_LOCK_HELD="false"
    return 0
  fi
  [ "$OPERATION_LOCK_HELD" = "true" ] || return 0
  local owner="$OPERATION_LOCK_DIR/owner" pid started
  if [ -f "$owner" ] && [ ! -L "$owner" ]; then
    pid="$(/usr/bin/sed -n '1p' "$owner" 2>/dev/null || true)"
    started="$(/usr/bin/sed -n '2p' "$owner" 2>/dev/null || true)"
    if [ "$pid" = "$$" ] && [ "$started" = "$(process_started_at "$$")" ]; then
      /bin/rm -f "$owner"
      /bin/rmdir "$OPERATION_LOCK_DIR" 2>/dev/null || true
    fi
  fi
  OPERATION_LOCK_HELD="false"
}

seed_bundled_presets() {
  local presets_root="$PROJECT_ROOT/presets"
  [ -d "$presets_root" ] || return 0
  local themes_root="$STATE_ROOT/themes"
  [ ! -L "$themes_root" ] || fail "The saved theme library must not be a symlink."
  /bin/mkdir -p "$themes_root"
  [ "$(cd "$themes_root" && pwd -P)" = "$themes_root" ] \
    || fail "The saved theme library must be canonical."
  /bin/chmod 700 "$themes_root"
  safe_remove_bundled_preset() {
    local target="$1" base
    [ "$(/usr/bin/dirname "$target")" = "$themes_root" ] || fail "Refusing broad preset cleanup."
    base="$(/usr/bin/basename "$target")"
    case "$base" in preset-*) ;; *) fail "Refusing non-preset cleanup." ;; esac
    [ ! -L "$target" ] || fail "A bundled preset destination must not be a symlink."
    if [ -e "$target" ]; then
      [ -d "$target" ] && [ "$(cd "$target" && pwd -P)" = "$target" ] \
        || fail "A bundled preset destination is not a canonical directory."
      /bin/rm -rf "$target"
    fi
  }
  safe_remove_bundled_preset "$themes_root/preset-codex-1907-compatible"
  local src id dest entry
  for src in "$presets_root"/preset-*/; do
    [ -d "$src" ] || continue
    [ -f "${src}theme.json" ] || continue
    [ ! -L "$src" ] || fail "Bundled preset must not be a symlink: $src"
    id="$(/usr/bin/basename "$src")"
    dest="$themes_root/$id"
    safe_remove_bundled_preset "$dest"
    /bin/mkdir -p "$dest"
    /bin/chmod 700 "$dest"
    for entry in "$src"*; do
      [ -f "$entry" ] || continue
      [ ! -L "$entry" ] || fail "Bundled preset files must not be symlinks."
      /bin/cp "$entry" "$dest/"
    done
    /bin/chmod 600 "$dest"/* 2>/dev/null || true
  done
}

migrate_removed_presets() {
  [ -f "$THEME_DIR/theme.json" ] || return 0
  ensure_node_runtime
  local active_id
  active_id="$("$NODE" -e 'try{const t=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));process.stdout.write(t.id||"")}catch{}' "$THEME_DIR/theme.json")"
  [ "$active_id" = "preset-codex-1907-compatible" ] || return 0
  "$SCRIPT_DIR/switch-theme-macos.sh" --id preset-codex-1907-deep --no-apply >/dev/null
}

discover_codex_app() {
  local candidate="" identifier="" executable_name="" configured="${CODEX_APP_BUNDLE:-}"
  CODEX_BUNDLE=""
  for candidate in "$configured" \
    "/Applications/ChatGPT.app" "$HOME/Applications/ChatGPT.app" \
    "/Applications/Codex.app" "$HOME/Applications/Codex.app"; do
    [ -n "$candidate" ] || continue
    [ -f "$candidate/Contents/Info.plist" ] || continue
    identifier="$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$candidate/Contents/Info.plist" 2>/dev/null || true)"
    if [ "$identifier" = "com.openai.codex" ]; then CODEX_BUNDLE="$candidate"; break; fi
  done
  if [ -z "$CODEX_BUNDLE" ]; then
    candidate="$(/usr/bin/mdfind 'kMDItemCFBundleIdentifier == "com.openai.codex"' | /usr/bin/head -n 1)"
    if [ -n "$candidate" ] && [ -f "$candidate/Contents/Info.plist" ]; then
      identifier="$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$candidate/Contents/Info.plist" 2>/dev/null || true)"
      [ "$identifier" = "com.openai.codex" ] && CODEX_BUNDLE="$candidate"
    fi
  fi
  [ -n "$CODEX_BUNDLE" ] || fail "Could not find the official Codex app bundle (com.openai.codex)."
  [ ! -L "$CODEX_BUNDLE" ] || fail "The Codex app bundle path must not be a symlink."
  executable_name="$(/usr/bin/plutil -extract CFBundleExecutable raw -o - "$CODEX_BUNDLE/Contents/Info.plist")"
  CODEX_EXE="$CODEX_BUNDLE/Contents/MacOS/$executable_name"
  CODEX_VERSION="$(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - "$CODEX_BUNDLE/Contents/Info.plist")"
  [ -x "$CODEX_EXE" ] && [ -f "$CODEX_EXE" ] && [ ! -L "$CODEX_EXE" ] \
    || fail "Codex executable is missing or unsafe: $CODEX_EXE"
  export CODEX_BUNDLE CODEX_EXE CODEX_VERSION
}

codesign_team_id() {
  /usr/bin/codesign -dv --verbose=4 "$1" 2>&1 | /usr/bin/awk -F= '/^TeamIdentifier=/{print $2; exit}'
}

require_macos_runtime() {
  [ "$(/usr/bin/uname -s)" = "Darwin" ] || fail "This launcher requires macOS."
  [ -n "${CODEX_BUNDLE:-}" ] || fail "Discover the Codex app before validating its runtime."
  RUNTIME_NODE="$CODEX_BUNDLE/Contents/Resources/cua_node/bin/node"
  [ -x "$RUNTIME_NODE" ] && [ -f "$RUNTIME_NODE" ] && [ ! -L "$RUNTIME_NODE" ] \
    || fail "The signed Node.js runtime bundled with Codex was not found safely: $RUNTIME_NODE"
  /usr/bin/codesign --verify --deep --strict "$CODEX_BUNDLE" >/dev/null 2>&1 \
    || fail "The Codex app signature is not valid. Restore or reinstall the official app before continuing."
  /usr/bin/codesign --verify --strict "$RUNTIME_NODE" >/dev/null 2>&1 \
    || fail "The Node.js runtime bundled with Codex failed code-signature validation."
  CODEX_TEAM_ID="$(codesign_team_id "$CODEX_BUNDLE")"
  NODE_TEAM_ID="$(codesign_team_id "$RUNTIME_NODE")"
  [ "$CODEX_TEAM_ID" = "$EXPECTED_CODEX_TEAM_ID" ] \
    || fail "Unexpected Codex signing team: ${CODEX_TEAM_ID:-missing}."
  [ "$NODE_TEAM_ID" = "$CODEX_TEAM_ID" ] \
    || fail "The bundled Node.js signer does not match the Codex app signer."
  local machine_arch node_major
  machine_arch="$(/usr/bin/uname -m)"
  /usr/bin/file "$RUNTIME_NODE" | /usr/bin/grep -q "$machine_arch" \
    || fail "The Codex Node.js runtime does not match this Mac architecture ($machine_arch)."
  NODE_VERSION="$("$RUNTIME_NODE" --version)"
  node_major="${NODE_VERSION#v}"; node_major="${node_major%%.*}"
  case "$node_major" in ''|*[!0-9]*) fail "Could not parse bundled Node.js version: $NODE_VERSION" ;; esac
  [ "$node_major" -ge 20 ] || fail "Codex bundled Node.js $NODE_VERSION is too old; version 20 or newer is required."
  NODE="$RUNTIME_NODE"
  export NODE RUNTIME_NODE NODE_VERSION CODEX_TEAM_ID NODE_TEAM_ID
}

ensure_node_runtime() {
  discover_codex_app
  require_macos_runtime
}

codex_main_pids() {
  local pid command_line
  while read -r pid command_line; do
    [ -n "$pid" ] || continue
    case "$command_line" in "$CODEX_EXE"|"$CODEX_EXE "*) printf '%s\n' "$pid" ;; esac
  done < <(/bin/ps -axo pid=,command=)
}

codex_is_running() { [ -n "$(codex_main_pids)" ]; }

process_started_at() {
  /bin/ps -p "$1" -o lstart= 2>/dev/null | /usr/bin/awk '{$1=$1; print}'
}

release_codex_launchd_job() {
  /bin/launchctl remove "gui/$(/usr/bin/id -u)/$CODEX_APP_JOB_LABEL" >/dev/null 2>&1 || true
  /bin/launchctl remove "$CODEX_APP_JOB_LABEL" >/dev/null 2>&1 || true
  /bin/launchctl remove "$INJECTOR_JOB_LABEL" >/dev/null 2>&1 || true
}

stop_codex() {
  local allow_force="${1:-false}" deadline pid
  release_codex_launchd_job
  codex_is_running || return 0
  /usr/bin/osascript -e 'tell application id "com.openai.codex" to quit' >/dev/null 2>&1 || true
  deadline=$((SECONDS + 15))
  while codex_is_running && [ "$SECONDS" -lt "$deadline" ]; do /bin/sleep 0.25; done
  codex_is_running || return 0
  [ "$allow_force" = "true" ] \
    || fail "Codex did not close within 15 seconds; explicit restart authorization is required for a forced stop."
  while IFS= read -r pid; do [ -n "$pid" ] && /bin/kill -TERM "$pid" 2>/dev/null || true; done < <(codex_main_pids)
  deadline=$((SECONDS + 5))
  while codex_is_running && [ "$SECONDS" -lt "$deadline" ]; do /bin/sleep 0.25; done
  if codex_is_running; then
    while IFS= read -r pid; do [ -n "$pid" ] && /bin/kill -KILL "$pid" 2>/dev/null || true; done < <(codex_main_pids)
  fi
  /bin/sleep 0.5
  codex_is_running && fail "Codex could not be stopped safely."
}

state_field() {
  local key="$1" mode
  [ -f "$STATE_PATH" ] && [ ! -L "$STATE_PATH" ] \
    && [ "$(/usr/bin/stat -f '%u' "$STATE_PATH" 2>/dev/null)" = "$(/usr/bin/id -u)" ] \
    && [ "$(/usr/bin/stat -f '%z' "$STATE_PATH" 2>/dev/null)" -le 65536 ] 2>/dev/null \
    || return 1
  mode="$(/usr/bin/stat -f '%Lp' "$STATE_PATH" 2>/dev/null)"
  case "$mode" in 600|400) ;; *) return 1 ;; esac
  "$NODE" -e '
    const fs = require("node:fs");
    const value = JSON.parse(fs.readFileSync(process.argv[1], "utf8"))[process.argv[2]];
    if (value !== undefined && value !== null) process.stdout.write(String(value));
  ' "$STATE_PATH" "$key"
}

controller_process_matches() {
  local pid="$1" expected_start="$2" expected_node="$3" expected_controller="$4" expected_token="$5"
  local command_line actual_start
  case "$pid" in ''|*[!0-9]*) return 1 ;; esac
  [ "$pid" != "0" ] && [ -n "$expected_start" ] && [ -n "$expected_node" ] \
    && [ -n "$expected_controller" ] && [[ "$expected_token" =~ ^[a-f0-9]{32,128}$ ]] || return 1
  /bin/kill -0 "$pid" 2>/dev/null || return 1
  command_line="$(/bin/ps -p "$pid" -o command= 2>/dev/null || true)"
  case "$command_line" in "$expected_node $expected_controller "*) ;; *) return 1 ;; esac
  case " $command_line " in *" --instance-token $expected_token "*) ;; *) return 1 ;; esac
  actual_start="$(process_started_at "$pid")"
  [ -n "$actual_start" ] && [ "$actual_start" = "$expected_start" ]
}

legacy_injector_process_matches() {
  local pid="$1" expected_start="$2" expected_node="$3" expected_injector="$4"
  local command_line actual_start
  case "$pid" in ''|*[!0-9]*) return 1 ;; esac
  [ "$pid" != "0" ] && [ -n "$expected_start" ] && [ -n "$expected_node" ] && [ -n "$expected_injector" ] || return 1
  /bin/kill -0 "$pid" 2>/dev/null || return 1
  command_line="$(/bin/ps -p "$pid" -o command= 2>/dev/null || true)"
  case "$command_line" in "$expected_node $expected_injector --watch "*) ;; *) return 1 ;; esac
  actual_start="$(process_started_at "$pid")"
  [ -n "$actual_start" ] && [ "$actual_start" = "$expected_start" ]
}

stop_identity_bound_process() {
  local kind="$1" pid="$2" started="$3" node="$4" program="$5" token="${6:-}"
  local deadline matcher="controller_process_matches"
  [ "$kind" = "legacy" ] && matcher="legacy_injector_process_matches"
  if ! /bin/kill -0 "$pid" 2>/dev/null; then return 0; fi
  if [ "$matcher" = "controller_process_matches" ]; then
    controller_process_matches "$pid" "$started" "$node" "$program" "$token" || return 1
  else
    legacy_injector_process_matches "$pid" "$started" "$node" "$program" || return 1
  fi
  /bin/kill -TERM "$pid" 2>/dev/null || true
  deadline=$((SECONDS + 14))
  while /bin/kill -0 "$pid" 2>/dev/null && [ "$SECONDS" -lt "$deadline" ]; do /bin/sleep 0.2; done
  if /bin/kill -0 "$pid" 2>/dev/null; then
    if [ "$matcher" = "controller_process_matches" ]; then
      controller_process_matches "$pid" "$started" "$node" "$program" "$token" || return 1
    else
      legacy_injector_process_matches "$pid" "$started" "$node" "$program" || return 1
    fi
    /bin/kill -KILL "$pid" 2>/dev/null || true
  fi
  deadline=$((SECONDS + 2))
  while /bin/kill -0 "$pid" 2>/dev/null && [ "$SECONDS" -lt "$deadline" ]; do /bin/sleep 0.1; done
  ! /bin/kill -0 "$pid" 2>/dev/null
}

stop_recorded_controller() {
  [ -f "$STATE_PATH" ] || return 0
  local schema transport pid session started node controller token
  schema="$(state_field schemaVersion 2>/dev/null || true)"
  if [ "$schema" = "4" ]; then
    pid="$(state_field injectorPid 2>/dev/null || true)"
    case "$pid" in ''|*[!0-9]*) printf 'Legacy injector PID is invalid; state was preserved.\n' >&2; return 1 ;; esac
    if [ "$pid" = "0" ]; then release_codex_launchd_job; return 0; fi
    started="$(state_field injectorStartedAt 2>/dev/null || true)"
    node="$(state_field nodePath 2>/dev/null || true)"
    controller="$(state_field injectorPath 2>/dev/null || true)"
    [ "$node" = "${RUNTIME_NODE:-}" ] \
      && { [ "$controller" = "$INJECTOR" ] || [ "$controller" = "$INSTALL_ROOT/scripts/injector.mjs" ]; } \
      || { printf 'Legacy injector paths are not trusted; state was preserved.\n' >&2; return 1; }
    stop_identity_bound_process legacy "$pid" "$started" "$node" "$controller" \
      || { printf 'Legacy injector identity mismatch; state was preserved.\n' >&2; return 1; }
    release_codex_launchd_job
    return 0
  fi
  [ "$schema" = "5" ] || { printf 'Unsupported or damaged state; state was preserved.\n' >&2; return 1; }
  transport="$(state_field transport 2>/dev/null || true)"
  [ "$transport" = "pipe" ] || { printf 'Unexpected state transport; state was preserved.\n' >&2; return 1; }
  pid="$(state_field controllerPid 2>/dev/null || true)"
  case "$pid" in ''|*[!0-9]*) printf 'Controller PID is invalid; state was preserved.\n' >&2; return 1 ;; esac
  session="$(state_field session 2>/dev/null || true)"
  if [ "$pid" = "0" ]; then
    case "$session" in paused|stopped|failed) return 0 ;; *) return 1 ;; esac
  fi
  started="$(state_field controllerStartedAt 2>/dev/null || true)"
  node="$(state_field nodePath 2>/dev/null || true)"
  controller="$(state_field controllerPath 2>/dev/null || true)"
  token="$(state_field instanceToken 2>/dev/null || true)"
  [ "$node" = "${RUNTIME_NODE:-}" ] \
    && { [ "$controller" = "$PIPE_CONTROLLER" ] \
      || [ "$controller" = "$INSTALL_ROOT/scripts/pipe-controller.mjs" ]; } \
    || { printf 'Controller paths do not match the verified runtime; state was preserved.\n' >&2; return 1; }
  stop_identity_bound_process controller "$pid" "$started" "$node" "$controller" "$token" \
    || { printf 'Controller identity mismatch; refusing to signal a live process.\n' >&2; return 1; }
}

pipe_session_is_active() {
  [ -f "$STATE_PATH" ] || return 1
  local schema transport session verified pid started node controller token
  schema="$(state_field schemaVersion 2>/dev/null || true)"
  transport="$(state_field transport 2>/dev/null || true)"
  session="$(state_field session 2>/dev/null || true)"
  verified="$(state_field verificationPass 2>/dev/null || true)"
  [ "$schema" = "5" ] && [ "$transport" = "pipe" ] && [ "$session" = "active" ] && [ "$verified" = "true" ] || return 1
  pid="$(state_field controllerPid 2>/dev/null || true)"
  started="$(state_field controllerStartedAt 2>/dev/null || true)"
  node="$(state_field nodePath 2>/dev/null || true)"
  controller="$(state_field controllerPath 2>/dev/null || true)"
  token="$(state_field instanceToken 2>/dev/null || true)"
  [ "$node" = "${RUNTIME_NODE:-}" ] \
    && { [ "$controller" = "$PIPE_CONTROLLER" ] \
      || [ "$controller" = "$INSTALL_ROOT/scripts/pipe-controller.mjs" ]; } || return 1
  controller_process_matches "$pid" "$started" "$node" "$controller" "$token"
}

recorded_controller_is_running() {
  [ -f "$STATE_PATH" ] && [ ! -L "$STATE_PATH" ] || return 1
  local schema transport pid started node controller token
  schema="$(state_field schemaVersion 2>/dev/null || true)"
  transport="$(state_field transport 2>/dev/null || true)"
  [ "$schema" = "5" ] && [ "$transport" = "pipe" ] || return 1
  pid="$(state_field controllerPid 2>/dev/null || true)"
  started="$(state_field controllerStartedAt 2>/dev/null || true)"
  node="$(state_field nodePath 2>/dev/null || true)"
  controller="$(state_field controllerPath 2>/dev/null || true)"
  token="$(state_field instanceToken 2>/dev/null || true)"
  [ "$node" = "${RUNTIME_NODE:-}" ] \
    && { [ "$controller" = "$PIPE_CONTROLLER" ] \
      || [ "$controller" = "$INSTALL_ROOT/scripts/pipe-controller.mjs" ]; } || return 1
  controller_process_matches "$pid" "$started" "$node" "$controller" "$token"
}

recorded_session_was_managed() {
  [ -f "$STATE_PATH" ] && [ ! -L "$STATE_PATH" ] || return 1
  local schema transport session pid started node program token
  schema="$(state_field schemaVersion 2>/dev/null || true)"
  session="$(state_field session 2>/dev/null || true)"
  if [ "$schema" = "4" ]; then
    pid="$(state_field injectorPid 2>/dev/null || true)"
    started="$(state_field injectorStartedAt 2>/dev/null || true)"
    node="$(state_field nodePath 2>/dev/null || true)"
    program="$(state_field injectorPath 2>/dev/null || true)"
    case "$pid" in ''|*[!0-9]*) return 1 ;; esac
    [ "$node" = "${RUNTIME_NODE:-}" ] \
      && { [ "$program" = "$INJECTOR" ] || [ "$program" = "$INSTALL_ROOT/scripts/injector.mjs" ]; } \
      || return 1
    if /bin/kill -0 "$pid" 2>/dev/null; then
      legacy_injector_process_matches "$pid" "$started" "$node" "$program"
      return $?
    fi
    return 0
  fi
  [ "$schema" = "5" ] || return 1
  case "$session" in active|starting) ;; *) return 1 ;; esac
  transport="$(state_field transport 2>/dev/null || true)"
  [ "$transport" = "pipe" ] || return 1
  pid="$(state_field controllerPid 2>/dev/null || true)"
  started="$(state_field controllerStartedAt 2>/dev/null || true)"
  node="$(state_field nodePath 2>/dev/null || true)"
  program="$(state_field controllerPath 2>/dev/null || true)"
  token="$(state_field instanceToken 2>/dev/null || true)"
  case "$pid" in ''|*[!0-9]*) return 1 ;; esac
  [ "$node" = "${RUNTIME_NODE:-}" ] \
    && { [ "$program" = "$PIPE_CONTROLLER" ] \
      || [ "$program" = "$INSTALL_ROOT/scripts/pipe-controller.mjs" ]; } \
    || return 1
  if /bin/kill -0 "$pid" 2>/dev/null; then
    controller_process_matches "$pid" "$started" "$node" "$program" "$token"
    return $?
  fi
  return 0
}

generate_controller_token() {
  "$NODE" -e 'process.stdout.write(require("node:crypto").randomBytes(32).toString("hex"))'
}

launch_pipe_controller() {
  local token="$1" current_user current_logname current_tmp current_lang
  [ -f "$PIPE_CONTROLLER" ] && [ ! -L "$PIPE_CONTROLLER" ] || fail "Private pipe controller is missing or unsafe."
  [ -f "$INJECTOR" ] && [ ! -L "$INJECTOR" ] || fail "Skin engine is missing or unsafe."
  current_user="${USER:-$(/usr/bin/id -un)}"
  current_logname="${LOGNAME:-$current_user}"
  current_tmp="${TMPDIR:-/tmp}"
  current_lang="${LANG:-en_US.UTF-8}"
  /usr/bin/nohup /usr/bin/env -i \
    HOME="$HOME" USER="$current_user" LOGNAME="$current_logname" TMPDIR="$current_tmp" \
    LANG="$current_lang" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
    "$NODE" "$PIPE_CONTROLLER" \
      --codex-bundle "$CODEX_BUNDLE" \
      --codex-exe "$CODEX_EXE" \
      --codex-version "$CODEX_VERSION" \
      --codex-team-id "$CODEX_TEAM_ID" \
      --theme-dir "$THEME_DIR" \
      --state-path "$STATE_PATH" \
      --skin-version "$SKIN_VERSION" \
      --node-path "$NODE" \
      --node-version "$NODE_VERSION" \
      --instance-token "$token" >/dev/null 2>&1 &
  printf '%s\n' "$!"
}

wait_for_controller_active() {
  local pid="$1" token="$2" deadline=$((SECONDS + 45)) saved_token
  while [ "$SECONDS" -lt "$deadline" ]; do
    /bin/kill -0 "$pid" 2>/dev/null || return 1
    if [ -f "$STATE_PATH" ]; then
      saved_token="$(state_field instanceToken 2>/dev/null || true)"
      [ "$saved_token" = "$token" ] && pipe_session_is_active && return 0
    fi
    /bin/sleep 0.25
  done
  return 1
}

wait_for_active_theme() {
  local expected="$1" timeout_seconds="${2:-20}" deadline=$((SECONDS + timeout_seconds)) active verified
  while [ "$SECONDS" -lt "$deadline" ]; do
    if pipe_session_is_active; then
      active="$(state_field activeThemeId 2>/dev/null || true)"
      verified="$(state_field verificationPass 2>/dev/null || true)"
      [ "$active" = "$expected" ] && [ "$verified" = "true" ] && return 0
    fi
    /bin/sleep 0.2
  done
  return 1
}

write_paused_state() {
  ensure_state_root
  "$NODE" -e '
    const fs = require("node:fs");
    const [file, version, controller, node, nodeVersion, themeDir] = process.argv.slice(1);
    const state = {
      schemaVersion: 5, transport: "pipe", session: "paused", controllerProtocol: 1,
      controllerPid: 0, controllerStartedAt: "", controllerPath: controller,
      instanceToken: "", nodePath: node, nodeVersion, themeDir,
      skinVersion: version, platform: "macos", verificationPass: false,
      activeThemeId: "", themeRevision: "", targetCount: 0,
      pausedAt: new Date().toISOString(), updatedAt: new Date().toISOString()
    };
    const temp = `${file}.${process.pid}.tmp`;
    fs.writeFileSync(temp, `${JSON.stringify(state, null, 2)}\n`, { flag: "wx", mode: 0o600 });
    fs.renameSync(temp, file);
    fs.chmodSync(file, 0o600);
  ' "$STATE_PATH" "$SKIN_VERSION" "$PIPE_CONTROLLER" "$NODE" "$NODE_VERSION" "$THEME_DIR"
}

launch_codex_normally() {
  release_codex_launchd_job
  /usr/bin/open "$CODEX_BUNDLE"
}
