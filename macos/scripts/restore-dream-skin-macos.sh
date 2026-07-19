#!/bin/bash

set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd -P)/common-macos.sh"

RESTORE_BASE_THEME="false"
RESTART_CODEX="false"
UNINSTALL="false"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --restore-base-theme) RESTORE_BASE_THEME="true"; shift ;;
    --restart-codex) RESTART_CODEX="true"; shift ;;
    --uninstall) UNINSTALL="true"; RESTORE_BASE_THEME="true"; shift ;;
    *) fail "Unknown restore argument: $1" ;;
  esac
done

remove_marker_launcher() {
  local target="$1"
  if [ -L "$target" ]; then
    printf 'Preserved symlink at Desktop launcher path: %s\n' "$target" >&2
    return 0
  fi
  if [ -f "$target" ] && /usr/bin/grep -F -x -q '# CodexDreamSkinStudio launcher' "$target"; then
    /bin/rm -f "$target"
  elif [ -e "$target" ]; then
    printf 'Preserved unrelated Desktop item: %s\n' "$target" >&2
  fi
}

validate_swiftbar_backup() {
  local backup_path="$1"
  "$NODE" - "$backup_path" <<'SWIFTBAR_BACKUP_VALIDATE_NODE'
const fs = require("node:fs");

const backupPath = process.argv[2];
const maxBytes = 4096;
let descriptor;
try {
  descriptor = fs.openSync(backupPath,
    fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW | fs.constants.O_NONBLOCK);
  const stat = fs.fstatSync(descriptor);
  if (!stat.isFile() || stat.uid !== process.getuid() || stat.nlink !== 1 ||
      (stat.mode & 0o077) !== 0 || stat.size < 1 || stat.size > maxBytes) {
    throw new Error("backup must be a bounded, private, singly-linked regular file");
  }
  const saved = JSON.parse(fs.readFileSync(descriptor, "utf8"));
  const keys = saved && typeof saved === "object" && !Array.isArray(saved)
    ? Object.keys(saved).sort()
    : [];
  if (keys.join(",") !== "hadValue,schemaVersion,value" ||
      saved.schemaVersion !== 1 || typeof saved.hadValue !== "boolean" ||
      typeof saved.value !== "string" || (!saved.hadValue && saved.value !== "") ||
      saved.value.includes("\0")) {
    throw new Error("backup JSON does not match the expected schema");
  }
  process.stdout.write(Buffer.from(JSON.stringify(saved), "utf8").toString("base64"));
} catch (error) {
  console.error(`Unsafe SwiftBar settings backup: ${error.message}`);
  process.exitCode = 2;
} finally {
  if (descriptor !== undefined) fs.closeSync(descriptor);
}
SWIFTBAR_BACKUP_VALIDATE_NODE
}

restore_swiftbar_plugin_directory() {
  local plugin_dir="$STATE_ROOT/menubar" validated_backup=""
  if [ -e "$PRIOR_SWIFTBAR_PLUGIN_PATH" ] || [ -L "$PRIOR_SWIFTBAR_PLUGIN_PATH" ]; then
    validated_backup="$(validate_swiftbar_backup "$PRIOR_SWIFTBAR_PLUGIN_PATH")" \
      || fail "The SwiftBar settings backup is unsafe or corrupt; uninstall stopped before changing SwiftBar settings."
    "$NODE" -e '
      const { spawnSync } = require("node:child_process");
      const [encodedBackup, pluginDir] = process.argv.slice(1);
      const saved = JSON.parse(Buffer.from(encodedBackup, "base64").toString("utf8"));
      const read = spawnSync("/usr/bin/defaults", ["read", "com.ameba.SwiftBar", "PluginDirectory"],
        { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] });
      const current = read.status === 0 ? read.stdout.replace(/\n$/, "") : null;
      if (current !== pluginDir) process.exit(0);
      const args = saved.hadValue
        ? ["write", "com.ameba.SwiftBar", "PluginDirectory", "-string", saved.value]
        : ["delete", "com.ameba.SwiftBar", "PluginDirectory"];
      const result = spawnSync("/usr/bin/defaults", args, { stdio: "ignore" });
      if (result.status !== 0) process.exit(result.status || 1);
    ' "$validated_backup" "$plugin_dir" \
      || fail "Could not safely restore SwiftBar's prior plugin directory."
    return 0
  fi
  local current
  current="$(/usr/bin/defaults read com.ameba.SwiftBar PluginDirectory 2>/dev/null || true)"
  if [ "$current" = "$plugin_dir" ]; then
    /usr/bin/defaults delete com.ameba.SwiftBar PluginDirectory >/dev/null 2>&1 || true
  fi
}

discover_codex_app
require_macos_runtime
ensure_state_root
acquire_operation_lock
trap 'release_operation_lock' EXIT

# Validate uninstall metadata before stopping Codex or restoring configuration.
# The restore function validates it again immediately before changing defaults.
if [ "$UNINSTALL" = "true" ] \
  && { [ -e "$PRIOR_SWIFTBAR_PLUGIN_PATH" ] || [ -L "$PRIOR_SWIFTBAR_PLUGIN_PATH" ]; }; then
  validate_swiftbar_backup "$PRIOR_SWIFTBAR_PLUGIN_PATH" >/dev/null \
    || fail "The SwiftBar settings backup is unsafe or corrupt; uninstall made no lifecycle or settings changes."
fi

if [ -f "$STATE_PATH" ]; then
  stop_recorded_controller \
    || fail "The recorded controller could not be stopped safely; restore stopped."
fi
release_codex_launchd_job
if codex_is_running; then stop_codex true; fi

if [ "$RESTORE_BASE_THEME" = "true" ]; then
  "$NODE" "$SCRIPT_DIR/theme-config.mjs" restore "$CONFIG_PATH" "$THEME_BACKUP_PATH"
fi

/bin/rm -f "$STATE_PATH"
if [ "$UNINSTALL" = "true" ]; then
  restore_swiftbar_plugin_directory
  for launcher in \
    "$HOME/Desktop/Codex Dream Skin.command" \
    "$HOME/Desktop/Codex Dream Skin - Customize.command" \
    "$HOME/Desktop/Codex Dream Skin - Verify.command" \
    "$HOME/Desktop/Codex Dream Skin - Restore.command"; do
    remove_marker_launcher "$launcher"
  done
  remove_exact_owned_tree "$INSTALL_ROOT" \
    "$HOME/.codex/codex-dream-skin-studio" "$HOME/.codex"
  remove_exact_owned_tree "$STATE_ROOT" \
    "$HOME/Library/Application Support/CodexDreamSkinStudio" \
    "$HOME/Library/Application Support"
fi

if [ "$RESTART_CODEX" = "true" ]; then launch_codex_normally; fi
if [ "$UNINSTALL" = "true" ]; then
  printf 'Codex Dream Skin Studio was fully uninstalled; owned private state and marker launchers were removed.\n'
else
  printf 'Codex Dream Skin Studio was removed from the active Codex session.\n'
fi
