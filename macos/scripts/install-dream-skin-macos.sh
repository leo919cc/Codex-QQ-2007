#!/bin/bash

set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd -P)/common-macos.sh"

CREATE_LAUNCHERS="true"
LAUNCH_AFTER_INSTALL="true"
IN_PLACE="false"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --no-launchers) CREATE_LAUNCHERS="false"; shift ;;
    --no-launch) LAUNCH_AFTER_INSTALL="false"; shift ;;
    --in-place) IN_PLACE="true"; shift ;;
    *) fail "Unknown installer argument: $1" ;;
  esac
done

copy_runtime_file() {
  local destination_root="$1" relative="$2" source="$PROJECT_ROOT/$relative" destination="$destination_root/$relative"
  [ -f "$source" ] && [ ! -L "$source" ] || fail "Runtime manifest item is missing or unsafe: $relative"
  /bin/mkdir -p "$(/usr/bin/dirname "$destination")"
  /bin/cp "$source" "$destination"
  /bin/chmod 600 "$destination"
}

deploy_project() {
  local parent temporary previous relative
  parent="$(/usr/bin/dirname "$INSTALL_ROOT")"
  [ ! -L "$parent" ] || fail "The Codex configuration directory must not be a symlink."
  /bin/mkdir -p "$parent"
  require_canonical_directory "$parent" "The Codex configuration directory"
  temporary="$(/usr/bin/mktemp -d "$parent/.codex-dream-skin-install.XXXXXX")"
  previous="$INSTALL_ROOT.previous.$$"
  [ ! -e "$previous" ] && [ ! -L "$previous" ] || fail "A stale installer backup already exists."
  /bin/chmod 700 "$temporary"

  local files=(
    "LICENSE" "NOTICE.md" "README.md" "VERSION" "package.json"
    "Install Menu Bar.command" "Customize Codex Dream Skin.command"
    "Restore Codex Dream Skin.command" "Start Codex Dream Skin.command"
    "Verify Codex Dream Skin.command"
    "menubar/codex_dream_skin.10s.sh"
    "assets/dream-skin.css" "assets/renderer-inject.js" "assets/theme.json" "assets/qq2007-icons.png"
    "scripts/apply-from-menubar-macos.sh" "scripts/cdp-pipe.mjs"
    "scripts/codex-2007-personalization.mjs" "scripts/common-macos.sh"
    "scripts/customize-theme-macos.sh" "scripts/doctor-macos.sh"
    "scripts/image-metadata.mjs" "scripts/injector.mjs"
    "scripts/install-dream-skin-macos.sh" "scripts/install-menubar-macos.sh"
    "scripts/load-image-theme-macos.sh" "scripts/pause-dream-skin-macos.sh"
    "scripts/personalize-codex-2007-macos.sh" "scripts/pipe-controller.mjs"
    "scripts/replace-codex-1907-qq-show-macos.sh" "scripts/restore-dream-skin-macos.sh"
    "scripts/sanitize-user-image.mjs" "scripts/set-codex-1907-status-macos.sh"
    "scripts/stage-theme.mjs" "scripts/start-dream-skin-macos.sh"
    "scripts/status-dream-skin-macos.sh" "scripts/switch-theme-macos.sh"
    "scripts/theme-config.mjs" "scripts/verify-dream-skin-macos.sh" "scripts/write-theme.mjs"
    "presets/preset-amber-dusk/background.jpg" "presets/preset-amber-dusk/theme.json"
    "presets/preset-codex-1907-deep/assistant.png" "presets/preset-codex-1907-deep/background.jpg"
    "presets/preset-codex-1907-deep/qq-show.png" "presets/preset-codex-1907-deep/theme.json"
    "presets/preset-cyber-neon/background.jpg" "presets/preset-cyber-neon/theme.json"
    "presets/preset-forest-mist/background.jpg" "presets/preset-forest-mist/theme.json"
    "presets/preset-midnight-aurora/background.jpg" "presets/preset-midnight-aurora/theme.json"
    "presets/preset-sakura-dawn/background.jpg" "presets/preset-sakura-dawn/theme.json"
  )
  for relative in "${files[@]}"; do copy_runtime_file "$temporary" "$relative"; done
  /bin/chmod 700 "$temporary"/*.command "$temporary"/scripts/*.sh
  /bin/chmod 700 "$temporary" "$temporary"/scripts "$temporary"/assets "$temporary"/presets "$temporary"/menubar

  if [ -L "$INSTALL_ROOT" ]; then fail "The install root must not be a symlink."; fi
  if [ -e "$INSTALL_ROOT" ]; then /bin/mv "$INSTALL_ROOT" "$previous"; fi
  if ! /bin/mv "$temporary" "$INSTALL_ROOT"; then
    [ -e "$previous" ] && /bin/mv "$previous" "$INSTALL_ROOT"
    fail "Could not install the private engine."
  fi
  [ ! -e "$previous" ] || /bin/rm -rf "$previous"
}

if [ "$IN_PLACE" = "false" ] && [ "$PROJECT_ROOT" != "$INSTALL_ROOT" ]; then
  discover_codex_app
  require_macos_runtime
  ensure_state_root
  acquire_operation_lock
  trap 'release_operation_lock' EXIT
  if [ -f "$STATE_PATH" ]; then
    stop_recorded_controller \
      || fail "Pause the currently installed skin before updating its engine files."
  fi
  codex_is_running && fail "Close Codex before installation."
  deploy_project
  install_args=(--in-place)
  [ "$CREATE_LAUNCHERS" = "true" ] || install_args+=(--no-launchers)
  [ "$LAUNCH_AFTER_INSTALL" = "true" ] || install_args+=(--no-launch)
  exec "$INSTALL_ROOT/scripts/install-dream-skin-macos.sh" "${install_args[@]}"
fi

discover_codex_app
require_macos_runtime
ensure_state_root
acquire_operation_lock
trap 'release_operation_lock' EXIT
if [ -f "$STATE_PATH" ]; then
  stop_recorded_controller || fail "Could not stop the previous managed session safely."
fi
codex_is_running && fail "Close Codex before installation so config.toml cannot be rewritten while the app is saving it."
/bin/rm -f "$STATE_PATH"
seed_bundled_presets
migrate_removed_presets
if [ ! -f "$THEME_DIR/theme.json" ]; then
  "$SCRIPT_DIR/switch-theme-macos.sh" --id preset-codex-1907-deep --no-apply >/dev/null
fi
[ -f "$CONFIG_PATH" ] || fail "Codex config is missing. Launch Codex once, close it, and rerun the installer."
"$NODE" "$INJECTOR" --check-payload --theme-dir "$THEME_DIR" >/dev/null
"$NODE" "$SCRIPT_DIR/theme-config.mjs" install "$CONFIG_PATH" "$THEME_BACKUP_PATH"

shell_quote() { printf '%q' "$1"; }

write_launcher() {
  local target="$1" command="$2" temporary
  [ ! -L "$target" ] || fail "Refusing to overwrite a Desktop symlink."
  if [ -e "$target" ] && { [ ! -f "$target" ] || ! /usr/bin/grep -F -x -q '# CodexDreamSkinStudio launcher' "$target"; }; then
    fail "Refusing to overwrite an unrelated Desktop item."
  fi
  temporary="$(/usr/bin/mktemp "$HOME/Desktop/.dream-skin-launcher.XXXXXX")"
  /usr/bin/printf '%s\n' '#!/bin/bash' '# CodexDreamSkinStudio launcher' 'set -e' "$command" > "$temporary"
  /bin/chmod 700 "$temporary"
  /bin/mv -f "$temporary" "$target"
}

if [ "$CREATE_LAUNCHERS" = "true" ]; then
  /bin/mkdir -p "$HOME/Desktop"
  [ ! -L "$HOME/Desktop" ] || fail "Desktop must not be a symlink for launcher installation."
  start_script="$(shell_quote "$SCRIPT_DIR/start-dream-skin-macos.sh")"
  customize_script="$(shell_quote "$SCRIPT_DIR/customize-theme-macos.sh")"
  verify_script="$(shell_quote "$SCRIPT_DIR/verify-dream-skin-macos.sh")"
  restore_script="$(shell_quote "$SCRIPT_DIR/restore-dream-skin-macos.sh")"
  write_launcher "$HOME/Desktop/Codex Dream Skin.command" "exec $start_script --prompt-restart"
  write_launcher "$HOME/Desktop/Codex Dream Skin - Customize.command" "exec $customize_script"
  write_launcher "$HOME/Desktop/Codex Dream Skin - Verify.command" "exec $verify_script"
  write_launcher "$HOME/Desktop/Codex Dream Skin - Restore.command" "exec $restore_script --restore-base-theme --restart-codex"
fi

printf 'Codex Dream Skin Studio %s installed with a private CDP pipe for Codex %s.\n' "$SKIN_VERSION" "$CODEX_VERSION"
if [ "$LAUNCH_AFTER_INSTALL" = "true" ]; then
  "$SCRIPT_DIR/start-dream-skin-macos.sh" --prompt-restart
fi
