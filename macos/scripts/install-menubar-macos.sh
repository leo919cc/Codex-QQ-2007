#!/bin/bash

# Install the SwiftBar plugin. Installing SwiftBar through Homebrew requires an
# explicit command-line opt-in; the double-click installer never runs brew.

set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd -P)/common-macos.sh"

INSTALL_SWIFTBAR="false"
# Verified against the signed assets on SwiftBar's official GitHub releases
# v2.0.1 and v2.1.0-beta-2; a future team change requires manual re-verification.
EXPECTED_SWIFTBAR_TEAM_ID="X93LWC49WV"
SWIFTBAR_DESIGNATED_REQUIREMENT='anchor apple generic and identifier "com.ameba.SwiftBar" and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "X93LWC49WV"'
while [ "$#" -gt 0 ]; do
  case "$1" in
    --install-swiftbar-with-brew) INSTALL_SWIFTBAR="true"; shift ;;
    --no-brew) INSTALL_SWIFTBAR="false"; shift ;;
    *) fail "Unknown argument: $1" ;;
  esac
done

PLUGIN_SRC="$PROJECT_ROOT/menubar/codex_dream_skin.10s.sh"
[ -f "$PLUGIN_SRC" ] && [ ! -L "$PLUGIN_SRC" ] || fail "Plugin source is missing or unsafe."

ENGINE_ROOT="$PROJECT_ROOT"
[ -d "$ENGINE_ROOT" ] && [ ! -L "$ENGINE_ROOT" ] \
  && [ "$(cd "$ENGINE_ROOT" && pwd -P)" = "$ENGINE_ROOT" ] \
  || fail "The menu engine root is missing, non-canonical, or a symlink."
for engine_file in \
  "$ENGINE_ROOT/scripts/status-dream-skin-macos.sh" \
  "$ENGINE_ROOT/scripts/apply-from-menubar-macos.sh" \
  "$ENGINE_ROOT/scripts/switch-theme-macos.sh"; do
  [ -f "$engine_file" ] && [ ! -L "$engine_file" ] \
    || fail "The menu engine manifest is incomplete or unsafe."
done

find_swiftbar_app() {
  local candidate
  for candidate in "/Applications/SwiftBar.app" "$HOME/Applications/SwiftBar.app"; do
    if [ -d "$candidate" ]; then
      /usr/bin/printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

verify_swiftbar_app() {
  local app="$1"
  local bundle_id="" team_id=""
  [ -f "$app/Contents/Info.plist" ] || fail "SwiftBar Info.plist is missing: $app"
  bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null)" || \
    fail "Cannot read the SwiftBar bundle identifier: $app"
  [ "$bundle_id" = "com.ameba.SwiftBar" ] || \
    fail "Unexpected app at $app (bundle identifier: $bundle_id)."
  /usr/bin/codesign --verify --deep --strict "$app" >/dev/null 2>&1 || \
    fail "SwiftBar failed macOS code-signature verification: $app"
  team_id="$(/usr/bin/codesign -d --verbose=4 "$app" 2>&1 \
    | /usr/bin/sed -n 's/^TeamIdentifier=//p')"
  [ "$team_id" = "$EXPECTED_SWIFTBAR_TEAM_ID" ] || \
    fail "SwiftBar is not signed by the expected official team: $app"
  /usr/bin/codesign --verify --strict \
    --requirements "$SWIFTBAR_DESIGNATED_REQUIREMENT" "$app" >/dev/null 2>&1 || \
    fail "SwiftBar failed the pinned official signing requirement: $app"
  /usr/sbin/spctl --assess --type execute "$app" >/dev/null 2>&1 || \
    fail "SwiftBar failed macOS Gatekeeper assessment: $app"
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

create_swiftbar_backup() {
  local backup_path="$1" present="$2" value="$3"
  "$NODE" - "$backup_path" "$present" "$value" <<'SWIFTBAR_BACKUP_CREATE_NODE'
const crypto = require("node:crypto");
const fs = require("node:fs");

const [backupPath, presentText, value] = process.argv.slice(2);
if (presentText !== "true" && presentText !== "false") {
  throw new Error("invalid prior-setting presence flag");
}
const saved = {
  schemaVersion: 1,
  hadValue: presentText === "true",
  value: presentText === "true" ? value : "",
};
const contents = `${JSON.stringify(saved, null, 2)}\n`;
if (Buffer.byteLength(contents, "utf8") > 4096 || saved.value.includes("\0")) {
  throw new Error("prior SwiftBar plugin directory is too large or unsafe to back up");
}
const temporary = `${backupPath}.${process.pid}.${crypto.randomBytes(8).toString("hex")}.tmp`;
let descriptor;
try {
  descriptor = fs.openSync(temporary,
    fs.constants.O_WRONLY | fs.constants.O_CREAT | fs.constants.O_EXCL |
      fs.constants.O_NOFOLLOW,
    0o600);
  fs.writeFileSync(descriptor, contents, "utf8");
  fs.fchmodSync(descriptor, 0o600);
  fs.fsyncSync(descriptor);
  fs.closeSync(descriptor);
  descriptor = undefined;
  fs.linkSync(temporary, backupPath);
  fs.unlinkSync(temporary);
  const finalStat = fs.lstatSync(backupPath);
  if (!finalStat.isFile() || finalStat.isSymbolicLink() || finalStat.uid !== process.getuid() ||
      finalStat.nlink !== 1 || (finalStat.mode & 0o777) !== 0o600) {
    throw new Error("atomic SwiftBar settings backup did not remain a private regular file");
  }
} catch (error) {
  if (descriptor !== undefined) fs.closeSync(descriptor);
  try { fs.unlinkSync(temporary); } catch {}
  throw error;
}
SWIFTBAR_BACKUP_CREATE_NODE
}

SWIFTBAR_APP="$(find_swiftbar_app || true)"
if [ -z "$SWIFTBAR_APP" ]; then
  if [ "$INSTALL_SWIFTBAR" != "true" ]; then
    fail "SwiftBar.app was not found. Install it from https://github.com/swiftbar/SwiftBar/releases, or explicitly opt in to Homebrew with: ./scripts/install-menubar-macos.sh --install-swiftbar-with-brew"
  fi

  HOMEBREW_BIN=""
  for candidate in "/opt/homebrew/bin/brew" "/usr/local/bin/brew"; do
    if [ -x "$candidate" ]; then HOMEBREW_BIN="$candidate"; break; fi
  done
  [ -n "$HOMEBREW_BIN" ] || \
    fail "Homebrew was not found at an official default path. Install SwiftBar manually from https://github.com/swiftbar/SwiftBar/releases."
  /usr/bin/printf 'Explicit opt-in received; installing SwiftBar via %s…\n' "$HOMEBREW_BIN"
  "$HOMEBREW_BIN" install --cask swiftbar || fail "Homebrew could not install SwiftBar."
  SWIFTBAR_APP="$(find_swiftbar_app || true)"
fi

[ -n "$SWIFTBAR_APP" ] || fail "SwiftBar installation completed but SwiftBar.app was not found."
verify_swiftbar_app "$SWIFTBAR_APP"
ensure_node_runtime

PLUGIN_DIR="$STATE_ROOT/menubar"
ensure_state_root
acquire_operation_lock
trap 'release_operation_lock' EXIT

if [ -e "$PRIOR_SWIFTBAR_PLUGIN_PATH" ] || [ -L "$PRIOR_SWIFTBAR_PLUGIN_PATH" ]; then
  validate_swiftbar_backup "$PRIOR_SWIFTBAR_PLUGIN_PATH" >/dev/null \
    || fail "The existing SwiftBar settings backup is unsafe or corrupt; no settings were changed."
else
  PRIOR_PLUGIN_VALUE=""
  PRIOR_PLUGIN_PRESENT="false"
  if PRIOR_PLUGIN_VALUE="$(/usr/bin/defaults read com.ameba.SwiftBar PluginDirectory 2>/dev/null)"; then
    PRIOR_PLUGIN_PRESENT="true"
  fi
  create_swiftbar_backup \
    "$PRIOR_SWIFTBAR_PLUGIN_PATH" "$PRIOR_PLUGIN_PRESENT" "$PRIOR_PLUGIN_VALUE" \
    || fail "Could not atomically save the prior SwiftBar plugin directory."
  validate_swiftbar_backup "$PRIOR_SWIFTBAR_PLUGIN_PATH" >/dev/null \
    || fail "The new SwiftBar settings backup failed its safety check; no settings were changed."
fi

[ ! -L "$PLUGIN_DIR" ] || fail "The menu plugin directory must not be a symlink."
/bin/mkdir -p "$PLUGIN_DIR"
/bin/chmod 700 "$PLUGIN_DIR"

PLUGIN_DST="$PLUGIN_DIR/codex_dream_skin.10s.sh"
[ ! -L "$PLUGIN_DST" ] || fail "The SwiftBar plugin destination must not be a symlink."
PLUGIN_TMP="$(/usr/bin/mktemp "$PLUGIN_DIR/.plugin.XXXXXX")"
{
  printf '%s\n' '#!/bin/bash'
  printf 'export CODEX_DREAM_SKIN_ENGINE=%q\n' "$ENGINE_ROOT"
  # Skip the original shebang line from the template.
  /usr/bin/tail -n +2 "$PLUGIN_SRC"
} > "$PLUGIN_TMP"
/bin/chmod 700 "$PLUGIN_TMP"
/bin/mv -f "$PLUGIN_TMP" "$PLUGIN_DST"

/usr/bin/defaults write com.ameba.SwiftBar PluginDirectory -string "$PLUGIN_DIR" >/dev/null \
  || fail "Could not set SwiftBar's plugin directory."

/usr/bin/open -a "$SWIFTBAR_APP" || true
/bin/sleep 1
/usr/bin/open "swiftbar://refreshall" 2>/dev/null || true

printf '\n'
printf 'Menu bar plugin installed.\n'
printf '  Plugin folder: %s\n' "$PLUGIN_DIR"
printf '  Engine:        %s\n' "$ENGINE_ROOT"
printf '  SwiftBar:      %s\n' "$SWIFTBAR_APP"
printf '\n'
printf 'Look at the top-right menu bar for 🎨 Skin.\n'
printf 'If missing: SwiftBar → Preferences → Plugin Folder → %s\n' "$PLUGIN_DIR"
