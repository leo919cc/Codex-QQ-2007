#!/bin/bash

# Switch to a theme pack under themes/<id>/; the private controller watches
# only this user-owned theme directory and re-verifies every change.

set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd -P)/common-macos.sh"

THEME_ID=""
APPLY_NOW="true"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --id) THEME_ID="${2:-}"; shift 2 ;;
    --no-apply) APPLY_NOW="false"; shift ;;
    *) fail "Unknown argument: $1" ;;
  esac
done

[ -n "$THEME_ID" ] || fail "Usage: switch-theme-macos.sh --id <theme-id>"
case "$THEME_ID" in
  *[!A-Za-z0-9_-]*|'') fail "Theme id may contain only letters, numbers, underscores, and hyphens." ;;
esac
[ "${#THEME_ID}" -le 80 ] || fail "Theme id is too long."

ensure_state_root
acquire_operation_lock
trap 'release_operation_lock' EXIT
[ ! -L "$THEME_DIR" ] || fail "The active theme directory must not be a symlink."
THEMES_ROOT="$STATE_ROOT/themes"
SRC="$THEMES_ROOT/$THEME_ID"
[ ! -L "$THEMES_ROOT" ] && [ ! -L "$SRC" ] || fail "Theme library paths must not be symlinks."
[ -d "$SRC" ] || fail "Theme not found: $THEME_ID"
[ -f "$SRC/theme.json" ] || fail "theme.json missing in $THEME_ID"
ensure_node_runtime
if [ "$APPLY_NOW" != "true" ] && recorded_controller_is_running; then
  fail "--no-apply cannot replace the live theme while the managed controller is running; pause it first."
fi
themes_root_real="$(cd "$THEMES_ROOT" && pwd -P)"
src_real="$(cd "$SRC" && pwd -P)"
case "$src_real/" in "$themes_root_real/"*) ;; *) fail "Theme directory escapes the saved theme library." ;; esac

progress() {
  printf '%s\n' "$*" >&2
  notify_user "$*"
}

progress "Switching..."

stage="$(/usr/bin/mktemp -d "$STATE_ROOT/.theme-switch.XXXXXX")"
cleanup_stage() { /bin/rm -rf "$stage"; }
trap 'cleanup_stage; release_operation_lock' EXIT
/bin/mkdir -p "$THEME_DIR"
/bin/chmod 700 "$stage"
# Snapshot theme.json and its referenced image from stable, no-follow file
# descriptors. This closes the validation/copy TOCTOU window: after this
# command returns, edits or symlink swaps in themes/<id> cannot mix the pair
# that will be published to the live theme directory.
THEME_IMAGE="$("$NODE" "$SCRIPT_DIR/stage-theme.mjs" "$SRC" "$stage")" \
  || fail "Theme pack changed or failed staging: $THEME_ID"
# Validate the exact staged pair, not the mutable library directory. The
# injector performs the full schema, path, dimensions, and image checks.
"$NODE" "$INJECTOR" --check-payload --theme-dir "$stage" >/dev/null \
  || fail "Theme pack failed validation: $THEME_ID"
THEME_BYTES="$(/usr/bin/stat -f '%z' "$stage/$THEME_IMAGE")"
[ "$THEME_BYTES" -gt 0 ] && [ "$THEME_BYTES" -le 16777216 ] \
  || fail "Theme image must be non-empty and no larger than 16 MB."
/bin/chmod 600 "$stage/"*
for entry in "$stage/"*; do
  [ -f "$entry" ] || continue
  [ "$(/usr/bin/basename "$entry")" = "theme.json" ] && continue
  /bin/mv -f "$entry" "$THEME_DIR/"
done
# theme.json is the commit marker: the watcher never observes a config that
# references a partially copied image.
/bin/mv -f "$stage/theme.json" "$THEME_DIR/theme.json"
QQ_SHOW_IMAGE="$("$NODE" -e 'try{const t=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));process.stdout.write(t.decorations?.qqShow||"")}catch{}' "$THEME_DIR/theme.json")"
ASSISTANT_IMAGE="$("$NODE" -e 'try{const t=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));process.stdout.write(t.decorations?.assistant||"")}catch{}' "$THEME_DIR/theme.json")"
for entry in "$THEME_DIR/"*; do
  [ -f "$entry" ] || continue
  base="$(/usr/bin/basename "$entry")"
  if [ "$base" != "theme.json" ] && [ "$base" != "$THEME_IMAGE" ] \
    && [ "$base" != "$QQ_SHOW_IMAGE" ] && [ "$base" != "$ASSISTANT_IMAGE" ]; then
    /bin/rm -f "$entry"
  fi
done
/bin/rm -rf "$stage"
trap 'release_operation_lock' EXIT

THEME_NAME="$("$NODE" -e 'try{const t=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));process.stdout.write(t.name||"")}catch{}' "$THEME_DIR/theme.json" 2>/dev/null || true)"
[ -n "$THEME_NAME" ] || THEME_NAME="$THEME_ID"
ACTIVE_THEME_ID="$("$NODE" -e 'const t=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));process.stdout.write(t.id)' "$THEME_DIR/theme.json")"

if [ "$APPLY_NOW" != "true" ]; then
  progress "Ready: ${THEME_NAME} (not applied)"
  exit 0
fi

if pipe_session_is_active; then
  if wait_for_active_theme "$ACTIVE_THEME_ID" 20; then
    progress "Done: ${THEME_NAME}"
    exit 0
  fi
  alert_user "Theme changed but private-pipe verification failed."
  exit 1
fi

progress "Starting private skin session..."
if "$SCRIPT_DIR/start-dream-skin-macos.sh" --restart-existing; then
  progress "Done: ${THEME_NAME}"
  exit 0
fi

alert_user "Theme switched but private-pipe verification failed. Click Apply Skin."
exit 1
