#!/bin/bash

# Dynamically load one sanitized image as the active theme.

set -euo pipefail
umask 077
. "$(cd "$(dirname "$0")" && pwd -P)/common-macos.sh"

IMAGE=""
THEME_NAME=""
FROM_LIBRARY=""
APPLY_NOW="true"
APPEARANCE="auto"
SAFE_AREA="auto"
TASK_MODE="auto"
FOCUS_X=""
FOCUS_Y=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --file) IMAGE="${2:-}"; shift 2 ;;
    --from-library) FROM_LIBRARY="${2:-}"; shift 2 ;;
    --name) THEME_NAME="${2:-}"; shift 2 ;;
    --appearance) APPEARANCE="${2:-}"; shift 2 ;;
    --safe-area) SAFE_AREA="${2:-}"; shift 2 ;;
    --task-mode) TASK_MODE="${2:-}"; shift 2 ;;
    --focus-x) FOCUS_X="${2:-}"; shift 2 ;;
    --focus-y) FOCUS_Y="${2:-}"; shift 2 ;;
    --no-apply) APPLY_NOW="false"; shift ;;
    *) fail "Unknown argument: $1" ;;
  esac
done

case "$APPEARANCE" in auto|light|dark) ;; *) fail "Invalid appearance: $APPEARANCE" ;; esac
case "$SAFE_AREA" in auto|left|right|center|none) ;; *) fail "Invalid safe area: $SAFE_AREA" ;; esac
case "$TASK_MODE" in auto|ambient|banner|off) ;; *) fail "Invalid task mode: $TASK_MODE" ;; esac

ensure_state_root
acquire_operation_lock
trap 'release_operation_lock' EXIT
ensure_node_runtime
if [ "$APPLY_NOW" != "true" ] && recorded_controller_is_running; then
  fail "--no-apply cannot replace the live theme while the managed controller is running; pause it first."
fi
IMAGES_DIR="$STATE_ROOT/images"
THEMES_ROOT="$STATE_ROOT/themes"
[ ! -L "$IMAGES_DIR" ] && [ ! -L "$THEMES_ROOT" ] && [ ! -L "$THEME_DIR" ] \
  || fail "Theme storage paths must not be symlinks."
/bin/mkdir -p "$IMAGES_DIR" "$THEMES_ROOT" "$THEME_DIR"
/bin/chmod 700 "$IMAGES_DIR" "$THEMES_ROOT" "$THEME_DIR"

if [ -n "$FROM_LIBRARY" ]; then
  [ "$(/usr/bin/basename "$FROM_LIBRARY")" = "$FROM_LIBRARY" ] \
    || fail "Library image must be a filename, not a path."
  case "$FROM_LIBRARY" in
    *$'\n'*|*$'\r'*|*'|'*|*'"'*|*'\'*) fail "Unsafe library image filename." ;;
  esac
  IMAGE="$IMAGES_DIR/$FROM_LIBRARY"
fi

[ -n "$IMAGE" ] || fail "Pass --file <image> or --from-library <name-in-images-dir>"
[ -f "$IMAGE" ] || fail "Image not found: $IMAGE"

case "$IMAGE" in
  *.png|*.PNG|*.jpg|*.JPG|*.jpeg|*.JPEG|*.webp|*.WEBP|*.heic|*.HEIC|*.tif|*.tiff|*.TIF|*.TIFF) ;;
  *) fail "Unsupported image type: $IMAGE" ;;
esac

SOURCE_BYTES="$(/usr/bin/stat -f '%z' "$IMAGE")"
[ "$SOURCE_BYTES" -le 52428800 ] || fail "Image larger than 50 MB."

if [ -z "$THEME_NAME" ]; then
  base="$(/usr/bin/basename "$IMAGE")"
  THEME_NAME="${base%.*}"
fi
[ -n "$THEME_NAME" ] || THEME_NAME="我的主题"

progress() {
  printf '%s\n' "$*" >&2
  notify_user "$*"
}

progress "Loading image..."

image_name="background.jpg"
temporary="$THEME_DIR/.background.$$.tmp.jpg"
prepared="$THEME_DIR/$image_name"
cleanup_temporary() { /bin/rm -f "$temporary"; }
trap 'cleanup_temporary; release_operation_lock' EXIT

"$NODE" "$SCRIPT_DIR/sanitize-user-image.mjs" \
  --input "$IMAGE" --output "$temporary" --format jpeg --quality 82 --max-dimension 2400 >/dev/null \
  || fail "Could not safely prepare image. Use PNG/JPEG/HEIC/TIFF/WebP."
[ -s "$temporary" ] || fail "Prepared image is empty."
PREPARED_BYTES="$(/usr/bin/stat -f '%z' "$temporary")"
[ "$PREPARED_BYTES" -le 16777216 ] || fail "Prepared image larger than 16 MB."
/bin/chmod 600 "$temporary"
/bin/mv -f "$temporary" "$prepared"

theme_args=(
  custom
  --output-dir "$THEME_DIR"
  --image "$image_name"
  --name "$THEME_NAME"
  --tagline "Make something wonderful."
  --quote "MAKE SOMETHING WONDERFUL"
  --appearance "$APPEARANCE"
  --safe-area "$SAFE_AREA"
  --task-mode "$TASK_MODE"
)
[ -n "$FOCUS_X" ] && theme_args+=(--focus-x "$FOCUS_X")
[ -n "$FOCUS_Y" ] && theme_args+=(--focus-y "$FOCUS_Y")
"$NODE" "$SCRIPT_DIR/write-theme.mjs" "${theme_args[@]}" >/dev/null
/bin/chmod 600 "$THEME_DIR/$image_name" "$THEME_DIR/theme.json"
ACTIVE_THEME_ID="$("$NODE" -e 'const t=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));process.stdout.write(t.id)' "$THEME_DIR/theme.json")"
/usr/bin/find "$THEME_DIR" -maxdepth 1 -type f -name 'background.*' ! -name "$image_name" -delete
trap - EXIT
trap 'release_operation_lock' EXIT

lib_dir="$(/usr/bin/mktemp -d "$THEMES_ROOT/img-$(/bin/date '+%Y%m%d%H%M%S').XXXXXX")"
[ ! -L "$lib_dir" ] || fail "The new theme library directory must not be a symlink."
theme_id="$(/usr/bin/basename "$lib_dir")"
/bin/chmod 700 "$lib_dir"
/bin/cp -f "$THEME_DIR/$image_name" "$THEME_DIR/theme.json" "$lib_dir/"
/bin/chmod 600 "$lib_dir/"* 2>/dev/null || true

if [ "$APPLY_NOW" != "true" ]; then
  progress "Ready: ${THEME_NAME} (not applied)"
  exit 0
fi

if pipe_session_is_active; then
  if wait_for_active_theme "$ACTIVE_THEME_ID" 20; then
    progress "Done: ${THEME_NAME}"
    exit 0
  fi
  alert_user "Image saved but private-pipe verification failed."
  exit 1
fi

progress "Starting private skin session..."
if "$SCRIPT_DIR/start-dream-skin-macos.sh" --restart-existing; then
  progress "Done: ${THEME_NAME}"
  exit 0
fi

alert_user "Image saved but private-pipe verification failed. Click Apply Skin."
exit 1
