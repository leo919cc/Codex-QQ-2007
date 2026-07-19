#!/bin/bash

set -euo pipefail

# Keep the test runner itself from loading caller-supplied Node/OpenSSL/dynamic
# loader hooks before the runtime scripts have a chance to sanitize them.
unset NODE_OPTIONS NODE_PATH ELECTRON_RUN_AS_NODE
unset NODE_REDIRECT_WARNINGS NODE_V8_COVERAGE
unset DYLD_INSERT_LIBRARIES DYLD_LIBRARY_PATH DYLD_FRAMEWORK_PATH
unset DYLD_FALLBACK_LIBRARY_PATH DYLD_FALLBACK_FRAMEWORK_PATH
unset LD_PRELOAD LD_LIBRARY_PATH
unset OPENSSL_CONF OPENSSL_MODULES OPENSSL_ENGINES

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
NODE="${NODE:-/Applications/ChatGPT.app/Contents/Resources/cua_node/bin/node}"
[ -x "$NODE" ] || { printf 'Codex bundled Node.js was not found: %s\n' "$NODE" >&2; exit 1; }

/usr/bin/grep -F -q \
  'switch-theme-macos.sh" --id preset-codex-1907-deep --no-apply' \
  "$ROOT/scripts/install-dream-skin-macos.sh"

while IFS= read -r file; do /bin/bash -n "$file"; done < <(
  /usr/bin/find "$ROOT" -type f \( -name '*.sh' -o -name '*.command' \) \
    ! -path '*/release/*' -print
)
while IFS= read -r file; do "$NODE" --check "$file" >/dev/null; done < <(
  /usr/bin/find "$ROOT/scripts" "$ROOT/assets" "$ROOT/presets" -type f \( -name '*.mjs' -o -name '*.js' \) -print
)

if /usr/bin/grep -R -n -E 'dream-skin-skin|DREAM_SKIN_SKIN|1\.0\.0-rc2' \
  "$ROOT/scripts" "$ROOT/assets" >/dev/null; then
  printf 'Legacy release-candidate identifiers remain in runtime files.\n' >&2
  exit 1
fi
if /usr/bin/grep -R -n -E '(writeFile|rename|copyFile|rm).*app\.asar' "$ROOT/scripts" >/dev/null; then
  printf 'A runtime script appears to mutate app.asar.\n' >&2
  exit 1
fi
if /usr/bin/grep -R -n --include='*.sh' -E '/usr/bin/python3|(^|[[:space:]])eval([[:space:]]|$)' \
  "$ROOT/scripts" "$ROOT/menubar" >/dev/null; then
  printf 'Runtime shell (scripts + menu bar) must parse JSON with bundled Node.js or plain shell, without python3 or eval.\n' >&2
  exit 1
fi
if /usr/bin/grep -R -n --include='*.sh' -E '/usr/bin/osascript[[:space:]]+-e[[:space:]]+"' \
  "$ROOT/scripts" "$ROOT/menubar" >/dev/null; then
  printf 'Dynamic AppleScript must be passed through argv, not interpolated into osascript -e.\n' >&2
  exit 1
fi
if ! /usr/bin/grep -F -q 'sfimage=paintpalette.fill' \
  "$ROOT/menubar/codex_dream_skin.10s.sh"; then
  printf 'SwiftBar menu title must retain the Dream Skin palette icon.\n' >&2
  exit 1
fi
if ! /usr/bin/grep -F -q 'flag: "wx"' "$ROOT/scripts/write-theme.mjs"; then
  printf 'Theme writes must create randomized temporary files exclusively.\n' >&2
  exit 1
fi

"$NODE" "$ROOT/scripts/injector.mjs" --check-payload >/dev/null
"$NODE" "$ROOT/tests/image-metadata.test.mjs"
"$NODE" --test "$ROOT/tests/cdp-pipe.test.mjs"
"$NODE" "$ROOT/tests/injector-bootstrap.test.mjs"
"$NODE" --test "$ROOT/tests/managed-runtime.test.mjs"
"$NODE" --test "$ROOT/tests/pipe-controller.test.mjs"
"$NODE" "$ROOT/tests/lifecycle-hardening.test.mjs"
"$NODE" "$ROOT/tests/privacy-hardening.test.mjs"
"$NODE" "$ROOT/tests/supply-chain-policy.test.mjs"
"$NODE" --test "$ROOT/tests/swiftbar-backup-security.test.mjs"
"$NODE" "$ROOT/tests/renderer-inject.test.mjs"
"$NODE" "$ROOT/tests/release-matrix.test.mjs"
"$NODE" "$ROOT/tests/theme-stage.test.mjs"

# Every bundled preset must be a valid, injectable theme pack with a preset-* id.
for preset in "$ROOT"/presets/preset-*/; do
  [ -d "$preset" ] || continue
  PRESET_CHECK="$("$NODE" "$ROOT/scripts/injector.mjs" --check-payload --theme-dir "$preset")"
  "$NODE" -e '
    const fs = require("node:fs");
    const v = JSON.parse(process.argv[1]);
    const theme = JSON.parse(fs.readFileSync(process.argv[2], "utf8"));
    if (!v.pass || !String(theme.id).startsWith("preset-") || v.imageBytes < 1) process.exit(1);
  ' "$PRESET_CHECK" "$preset/theme.json"
done

TMP_RAW="$(/usr/bin/mktemp -d /tmp/codex-dream-skin-tests.XXXXXX)"
TMP="$(cd "$TMP_RAW" && pwd -P)"
TEST_INJECTOR_JOB_LABEL="com.openai.codex-dream-skin-studio.tests.$$"
DUMMY_PID=""
STATUS_PID=""
WATCH_PID=""
cleanup_tests() {
  if [ -n "$DUMMY_PID" ]; then
    /bin/kill -TERM "$DUMMY_PID" 2>/dev/null || true
    wait "$DUMMY_PID" 2>/dev/null || true
  fi
  if [ -n "$STATUS_PID" ]; then
    /bin/kill -TERM "$STATUS_PID" 2>/dev/null || true
    wait "$STATUS_PID" 2>/dev/null || true
  fi
  if [ -n "$WATCH_PID" ]; then
    /bin/kill -TERM "$WATCH_PID" 2>/dev/null || true
    wait "$WATCH_PID" 2>/dev/null || true
  fi
  /bin/rm -rf "$TMP"
}
trap cleanup_tests EXIT

"$NODE" "$ROOT/scripts/generate-qq2007-icons.mjs" --out "$TMP/qq2007-icons.png"
/usr/bin/cmp "$ROOT/assets/qq2007-icons.png" "$TMP/qq2007-icons.png"

# Standalone archives flatten macos/ to their root. Prompt guides and NOTICE
# must describe that layout and must not claim that Windows assets are bundled.
STANDALONE_ROOT="$TMP/standalone-root"
STANDALONE_DOCS="$TMP/standalone-source-docs"
/bin/mkdir -p "$STANDALONE_ROOT" \
  "$STANDALONE_DOCS/images/gallery" "$STANDALONE_DOCS/images/presets"
/usr/bin/printf '%s\n' \
  'macos/presets/preset-romantic-rose/ macos/assets/portal-hero.png macos/NOTICE.md windows/assets/theme.json' \
  > "$STANDALONE_DOCS/reference-background-prompt-guide.md"
/bin/cp "$STANDALONE_DOCS/reference-background-prompt-guide.md" \
  "$STANDALONE_DOCS/reference-background-prompt-guide.en.md"
/bin/cp "$STANDALONE_DOCS/reference-background-prompt-guide.md" \
  "$STANDALONE_DOCS/background-generation-prompts.md"
: > "$STANDALONE_DOCS/images/gallery/skin-01.jpg"
: > "$STANDALONE_DOCS/images/presets/romantic-rose-source.png"
: > "$STANDALONE_DOCS/images/hero-banner-red-white.png"
/usr/bin/printf '%s\n' \
  '- `presets/preset-romantic-rose/background.jpg`' \
  '- `../windows/assets/dream-reference.jpg`' \
  '- `../docs/images/presets/romantic-rose-source.png`' \
  "They are included at the maintainer's direction as a local theme preset, source archive, and real runtime previews." \
  > "$STANDALONE_ROOT/NOTICE.md"
"$ROOT/scripts/prepare-standalone-docs.sh" "$STANDALONE_ROOT" "$STANDALONE_DOCS"
/usr/bin/grep -F -q 'presets/preset-romantic-rose/' \
  "$STANDALONE_ROOT/docs/reference-background-prompt-guide.md"
/usr/bin/grep -F -q 'assets/portal-hero.png' \
  "$STANDALONE_ROOT/docs/reference-background-prompt-guide.md"
/usr/bin/grep -F -q 'https://github.com/Fei-Away/Codex-Dream-Skin/blob/main/windows/assets/theme.json' \
  "$STANDALONE_ROOT/docs/reference-background-prompt-guide.md"
[ -f "$STANDALONE_ROOT/docs/images/hero-banner-red-white.png" ]
/usr/bin/grep -F -q '`docs/images/presets/romantic-rose-source.png`' \
  "$STANDALONE_ROOT/NOTICE.md"
/usr/bin/grep -F -q 'not included in this macOS archive' \
  "$STANDALONE_ROOT/NOTICE.md"

# A standalone studio can build another archive from its already-rewritten
# docs. Source discovery must stay inside that studio and URL rewriting must
# be idempotent.
STANDALONE_SOURCE="$TMP/standalone-source"
STANDALONE_REPACK="$TMP/standalone-repack"
/bin/mkdir -p "$STANDALONE_SOURCE/scripts" "$STANDALONE_REPACK"
/bin/cp "$ROOT/scripts/prepare-standalone-docs.sh" "$STANDALONE_SOURCE/scripts/"
/bin/cp -R "$STANDALONE_ROOT/docs" "$STANDALONE_SOURCE/docs"
/bin/cp "$STANDALONE_ROOT/NOTICE.md" "$STANDALONE_REPACK/NOTICE.md"
"$STANDALONE_SOURCE/scripts/prepare-standalone-docs.sh" "$STANDALONE_REPACK"
REPACK_GUIDE="$STANDALONE_REPACK/docs/reference-background-prompt-guide.md"
/usr/bin/grep -F -q \
  'https://github.com/Fei-Away/Codex-Dream-Skin/blob/main/windows/assets/theme.json' \
  "$REPACK_GUIDE"
if /usr/bin/grep -E -q 'tree/main/windows/assets|blob/main/https://' "$REPACK_GUIDE"; then
  printf 'Standalone prompt URL rewriting is not idempotent.\n' >&2
  exit 1
fi

# The compact QQ2007 repository ships only its product guide. It must flatten
# repository paths and remain repackable from inside the standalone archive.
COMPACT_SOURCE="$TMP/compact-source"
COMPACT_ROOT="$TMP/compact-root"
COMPACT_REPACK="$TMP/compact-repack"
/bin/mkdir -p "$COMPACT_SOURCE/scripts" "$COMPACT_SOURCE/docs" \
  "$COMPACT_ROOT" "$COMPACT_REPACK"
/bin/cp "$ROOT/scripts/prepare-standalone-docs.sh" "$COMPACT_SOURCE/scripts/"
/bin/cp "$ROOT/../docs/CODEX-1907.md" "$COMPACT_SOURCE/docs/"
/bin/cp "$ROOT/../NOTICE.md" "$COMPACT_SOURCE/NOTICE.md"
"$COMPACT_SOURCE/scripts/prepare-standalone-docs.sh" "$COMPACT_ROOT"
/usr/bin/grep -F -q 'cd /path/to/codex-dream-skin-studio' \
  "$COMPACT_ROOT/docs/CODEX-1907.md"
/usr/bin/grep -F -q '`presets/preset-codex-1907-deep/`' "$COMPACT_ROOT/NOTICE.md"
/usr/bin/grep -F -q 'are not included in standalone archives' "$COMPACT_ROOT/NOTICE.md"
/bin/mkdir -p "$COMPACT_ROOT/scripts"
/bin/cp "$ROOT/scripts/prepare-standalone-docs.sh" "$COMPACT_ROOT/scripts/"
"$COMPACT_ROOT/scripts/prepare-standalone-docs.sh" "$COMPACT_REPACK"
/usr/bin/cmp "$COMPACT_ROOT/docs/CODEX-1907.md" "$COMPACT_REPACK/docs/CODEX-1907.md"
/usr/bin/cmp "$COMPACT_ROOT/NOTICE.md" "$COMPACT_REPACK/NOTICE.md"

# SwiftBar attributes are line-based; unsafe engine paths must never be emitted
# into bash= or param*= fields.
UNSAFE_ENGINE="$TMP/unsafe\"engine"
/bin/mkdir -p "$UNSAFE_ENGINE/scripts"
/usr/bin/printf '#!/bin/bash\ntrue\n' > "$UNSAFE_ENGINE/scripts/start-dream-skin-macos.sh"
/bin/chmod +x "$UNSAFE_ENGINE/scripts/start-dream-skin-macos.sh"
UNSAFE_MENU_OUTPUT="$(
  /usr/bin/env CODEX_DREAM_SKIN_ENGINE="$UNSAFE_ENGINE" \
    "$ROOT/menubar/codex_dream_skin.10s.sh"
)"
/usr/bin/printf '%s\n' "$UNSAFE_MENU_OUTPUT" | /usr/bin/grep -F -q \
  'Engine path contains unsupported SwiftBar characters'
if /usr/bin/printf '%s\n' "$UNSAFE_MENU_OUTPUT" | /usr/bin/grep -F -q 'bash='; then
  printf 'SwiftBar emitted command attributes for an unsafe engine path.\n' >&2
  exit 1
fi

MENU_HOME="$TMP/menu-home"
MENU_IMAGES="$MENU_HOME/Library/Application Support/CodexDreamSkinStudio/images"
/bin/mkdir -p "$MENU_IMAGES"
: > "$MENU_IMAGES/safe-image.png"
: > "$MENU_IMAGES/"$'bad\timage.png'
: > "$MENU_IMAGES/"$'bad\033image.png'
MENU_IMAGE_OUTPUT="$(
  /usr/bin/env HOME="$MENU_HOME" CODEX_DREAM_SKIN_ENGINE="$ROOT" \
    "$ROOT/menubar/codex_dream_skin.10s.sh"
)"
/usr/bin/printf '%s\n' "$MENU_IMAGE_OUTPUT" | /usr/bin/grep -F -q 'safe-image.png'
if /usr/bin/printf '%s\n' "$MENU_IMAGE_OUTPUT" | /usr/bin/grep -F -q 'bad'; then
  printf 'SwiftBar emitted a control-character image filename.\n' >&2
  exit 1
fi

# Shell integration tests need a Node runtime but GitHub's clean macOS runners
# do not include the official Codex app. Keep the production signature boundary
# intact: copy only the engine into the private test directory and override
# runtime discovery in that disposable copy.
RUNTIME_TEST_ROOT="$TMP/runtime-test-engine"
RUNTIME_TEST_NODE="$("$NODE" -e 'process.stdout.write(require("node:fs").realpathSync(process.execPath))')"
case "$RUNTIME_TEST_ROOT/" in "$TMP/"*) ;; *) exit 1 ;; esac
"$NODE" -e '
  const fs = require("node:fs");
  const path = require("node:path");
  const scripts = process.argv[1];
  const common = fs.readFileSync(path.join(scripts, "common-macos.sh"), "utf8");
  const ensureRuntime = common.match(/^ensure_node_runtime\(\) \{[\s\S]*?^\}/m)?.[0] || "";
  const migrate = common.match(/^migrate_removed_presets\(\) \{[\s\S]*?^\}/m)?.[0] || "";
  if (!ensureRuntime.includes("discover_codex_app") || !ensureRuntime.includes("require_macos_runtime")) process.exit(1);
  if (!migrate.includes("ensure_node_runtime")) process.exit(1);
  for (const name of ["switch-theme-macos.sh", "personalize-codex-2007-macos.sh"]) {
    const source = fs.readFileSync(path.join(scripts, name), "utf8");
    if (!/^ensure_node_runtime$/m.test(source.trim())) process.exit(1);
  }
  const pending = [scripts];
  while (pending.length > 0) {
    const current = pending.pop();
    for (const entry of fs.readdirSync(current, { withFileTypes: true })) {
      const file = path.join(current, entry.name);
      if (entry.isDirectory()) pending.push(file);
      else if (entry.isFile() && fs.readFileSync(file, "utf8").includes("DREAM_SKIN_TEST_")) process.exit(1);
    }
  }
' "$ROOT/scripts"
/bin/mkdir -p "$RUNTIME_TEST_ROOT"
/bin/cp -R "$ROOT/scripts" "$ROOT/assets" "$ROOT/presets" "$RUNTIME_TEST_ROOT/"
# If a --no-apply path ever regresses into startup, fail instead of launching Codex.
/usr/bin/printf '%s\n' '#!/bin/bash' \
  'printf "Test fixture refused to start Codex.\n" >&2' 'exit 97' \
  > "$RUNTIME_TEST_ROOT/scripts/start-dream-skin-macos.sh"
/bin/chmod 700 "$RUNTIME_TEST_ROOT/scripts/start-dream-skin-macos.sh"
/usr/bin/printf '%s\n' \
  '' \
  '# Test-copy override: production common-macos.sh remains unchanged.' \
  'ensure_node_runtime() {' \
  '  [ "${DREAM_SKIN_TEST_MODE:-}" = "1" ] || fail "Test runtime mode was not enabled."' \
  '  [ -x "${DREAM_SKIN_TEST_NODE:-}" ] && [ -f "$DREAM_SKIN_TEST_NODE" ] && [ ! -L "$DREAM_SKIN_TEST_NODE" ] || fail "Test Node is unsafe."' \
  '  NODE="$DREAM_SKIN_TEST_NODE"' \
  '  RUNTIME_NODE="$NODE"' \
  '  NODE_VERSION="$("$NODE" --version)"' \
  '  export NODE RUNTIME_NODE NODE_VERSION' \
  '}' >> "$RUNTIME_TEST_ROOT/scripts/common-macos.sh"
runtime_test_env() {
  /usr/bin/env -i PATH="/usr/bin:/bin:/usr/sbin:/sbin" LANG=C \
    DREAM_SKIN_TEST_MODE=1 DREAM_SKIN_TEST_NODE="$RUNTIME_TEST_NODE" "$@"
}

# seed_bundled_presets is idempotent and must never touch user custom-* packs.
/bin/mkdir -p "$TMP/seed-home"
runtime_test_env HOME="$TMP/seed-home" /bin/bash -c '
  . "$1/scripts/common-macos.sh"
  ensure_state_root
  themes="$STATE_ROOT/themes"
  /bin/mkdir -p "$themes/custom-keepme" "$themes/preset-codex-1907-compatible" "$STATE_ROOT/theme"
  : > "$themes/custom-keepme/theme.json"
  : > "$themes/preset-codex-1907-compatible/theme.json"
  /usr/bin/printf "%s\n" "{\"id\":\"preset-codex-1907-compatible\"}" > "$STATE_ROOT/theme/theme.json"
  seed_bundled_presets
  seed_bundled_presets
  [ -f "$themes/preset-midnight-aurora/theme.json" ] || exit 1
  [ -f "$themes/preset-midnight-aurora/background.jpg" ] || exit 1
  [ -f "$themes/custom-keepme/theme.json" ] || exit 1
  [ ! -e "$themes/preset-codex-1907-compatible" ] || exit 1
  migrate_removed_presets
  "$NODE" -e '\''const t=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));if(t.id!=="preset-codex-1907-deep")process.exit(1)'\'' "$STATE_ROOT/theme/theme.json"
  seeded="$(/usr/bin/find "$themes" -maxdepth 1 -type d -name "preset-*" | /usr/bin/wc -l | /usr/bin/tr -d " ")"
  [ "$seeded" -ge 4 ] || exit 1
' _ "$RUNTIME_TEST_ROOT"

SEED_LINK_HOME="$TMP/seed-link-home"
SEED_LINK_OUTSIDE="$TMP/seed-link-outside"
/bin/mkdir -p "$SEED_LINK_HOME/Library/Application Support/CodexDreamSkinStudio" \
  "$SEED_LINK_OUTSIDE"
: > "$SEED_LINK_OUTSIDE/keep-me"
/bin/ln -s "$SEED_LINK_OUTSIDE" \
  "$SEED_LINK_HOME/Library/Application Support/CodexDreamSkinStudio/themes"
if /usr/bin/env HOME="$SEED_LINK_HOME" /bin/bash -c '
  . "$1/scripts/common-macos.sh"
  ensure_state_root
  seed_bundled_presets
' _ "$ROOT" >/dev/null 2>&1; then
  printf 'Preset seeding unexpectedly followed a symlinked themes root.\n' >&2
  exit 1
fi
[ -f "$SEED_LINK_OUTSIDE/keep-me" ]

# Theme switches stage files and publish theme.json last, preserving a complete
# active pack while the watcher is running.
SWITCH_HOME="$TMP/switch-home"
SWITCH_STATE="$SWITCH_HOME/Library/Application Support/CodexDreamSkinStudio"
/bin/mkdir -p "$SWITCH_STATE/themes/preset-switch-fixture" "$SWITCH_STATE/theme"
/bin/cp "$ROOT/assets/portal-hero.png" "$SWITCH_STATE/themes/preset-switch-fixture/background.png"
/usr/bin/printf '%s\n' \
  '{"schemaVersion":1,"id":"preset-switch-fixture","name":"切换测试","image":"background.png"}' \
  > "$SWITCH_STATE/themes/preset-switch-fixture/theme.json"
/usr/bin/printf '%s\n' '{"schemaVersion":1,"id":"old","name":"旧主题","image":"old.png"}' \
  > "$SWITCH_STATE/theme/theme.json"
: > "$SWITCH_STATE/theme/old.png"
if runtime_test_env HOME="$SWITCH_HOME" \
  "$RUNTIME_TEST_ROOT/scripts/switch-theme-macos.sh" --id '../escape' --no-apply >/dev/null 2>&1; then
  printf 'switch-theme unexpectedly accepted a path traversal theme id.\n' >&2
  exit 1
fi
runtime_test_env HOME="$SWITCH_HOME" \
  "$RUNTIME_TEST_ROOT/scripts/switch-theme-macos.sh" --id preset-switch-fixture --no-apply >/dev/null
/usr/bin/cmp -s "$SWITCH_STATE/theme/background.png" \
  "$SWITCH_STATE/themes/preset-switch-fixture/background.png"
[ ! -e "$SWITCH_STATE/theme/old.png" ]
"$NODE" -e '
  const fs = require("fs");
  const theme = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  if (theme.id !== "preset-switch-fixture" || theme.name !== "切换测试") process.exit(1);
' "$SWITCH_STATE/theme/theme.json"
[ -z "$(/usr/bin/find "$SWITCH_STATE" -maxdepth 1 -name '.theme-switch.*' -print -quit)" ]

# Codex 2007 personalization updates the single deep preset and its replaceable art.
PERSONAL_HOME="$TMP/personal-home"
PERSONAL_STATE="$PERSONAL_HOME/Library/Application Support/CodexDreamSkinStudio"
/bin/mkdir -p "$PERSONAL_STATE/themes"
/bin/cp -R "$ROOT/presets/preset-codex-1907-deep" "$PERSONAL_STATE/themes/"
runtime_test_env HOME="$PERSONAL_HOME" \
  "$RUNTIME_TEST_ROOT/scripts/personalize-codex-2007-macos.sh" \
  --nickname '测试用户' \
  --signature '保持好奇，持续构建。' \
  --level 'LV09' \
  --status busy \
  --assistant "$ROOT/assets/portal-hero.png" \
  --qq-show "$ROOT/assets/portal-hero.png" \
  --no-apply >/dev/null
"$NODE" -e '
  const fs = require("node:fs");
  const path = require("node:path");
  const theme = JSON.parse(fs.readFileSync(path.join(process.argv[1], "preset-codex-1907-deep", "theme.json"), "utf8"));
  if (theme.profile.nickname !== "测试用户" || theme.profile.signature !== "保持好奇，持续构建。" ||
      theme.profile.level !== "LV09" || theme.profile.status !== "busy") process.exit(1);
  if (theme.tagline !== "保持好奇，持续构建。" || theme.brandSubtitle !== "测试用户 · 忙碌" ||
      theme.statusText !== "测试用户 · 忙碌 · LV09") process.exit(1);
  if (theme.decorations.assistant !== "assistant.png" || theme.decorations.qqShow !== "qq-show.png") process.exit(1);
' "$PERSONAL_STATE/themes"
runtime_test_env HOME="$PERSONAL_HOME" \
  "$RUNTIME_TEST_ROOT/scripts/switch-theme-macos.sh" --id preset-codex-1907-deep --no-apply >/dev/null
"$NODE" -e '
  const fs = require("node:fs");
  const theme = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  if (theme.id !== "preset-codex-1907-deep" || theme.profile.nickname !== "测试用户" ||
      theme.profile.signature !== "保持好奇，持续构建。" || theme.profile.level !== "LV09" ||
      theme.profile.status !== "busy") process.exit(1);
' "$PERSONAL_STATE/theme/theme.json"
/usr/bin/cmp -s "$PERSONAL_STATE/theme/assistant.png" \
  "$PERSONAL_STATE/themes/preset-codex-1907-deep/assistant.png"
/usr/bin/cmp -s "$PERSONAL_STATE/theme/qq-show.png" \
  "$PERSONAL_STATE/themes/preset-codex-1907-deep/qq-show.png"
PERSONAL_STATUS_JSON="$(/usr/bin/env HOME="$PERSONAL_HOME" \
  "$ROOT/scripts/status-dream-skin-macos.sh" --json)"
"$NODE" -e '
  const value = JSON.parse(process.argv[1]);
  if (value.session !== "off" || value.themeConfigured !== true) process.exit(1);
  for (const key of ["themeMode", "profileNickname", "profileStatus", "profileLevel"]) {
    if (Object.hasOwn(value, key)) process.exit(1);
  }
' "$PERSONAL_STATUS_JSON"
/bin/cp "$PERSONAL_STATE/themes/preset-codex-1907-deep/theme.json" \
  "$PERSONAL_STATE/deep-theme.before"
/bin/cp "$PERSONAL_STATE/themes/preset-codex-1907-deep/assistant.png" \
  "$PERSONAL_STATE/deep-assistant.before"
/bin/mv "$PERSONAL_STATE/themes/preset-codex-1907-deep/qq-show.png" \
  "$PERSONAL_STATE/themes/preset-codex-1907-deep/qq-show.original"
/bin/mkdir "$PERSONAL_STATE/themes/preset-codex-1907-deep/qq-show.png"
if runtime_test_env HOME="$PERSONAL_HOME" \
  "$RUNTIME_TEST_ROOT/scripts/personalize-codex-2007-macos.sh" --status offline \
  --assistant "$ROOT/assets/portal-hero.png" --qq-show "$ROOT/assets/portal-hero.png" \
  --no-apply >/dev/null 2>&1; then
  printf 'Codex 2007 personalization unexpectedly published over an invalid deep-preset asset.\n' >&2
  exit 1
fi
/usr/bin/cmp -s "$PERSONAL_STATE/themes/preset-codex-1907-deep/theme.json" \
  "$PERSONAL_STATE/deep-theme.before"
/usr/bin/cmp -s "$PERSONAL_STATE/themes/preset-codex-1907-deep/assistant.png" \
  "$PERSONAL_STATE/deep-assistant.before"
/bin/rmdir "$PERSONAL_STATE/themes/preset-codex-1907-deep/qq-show.png"
/bin/mv "$PERSONAL_STATE/themes/preset-codex-1907-deep/qq-show.original" \
  "$PERSONAL_STATE/themes/preset-codex-1907-deep/qq-show.png"
/bin/cp "$PERSONAL_STATE/themes/preset-codex-1907-deep/theme.json" \
  "$PERSONAL_STATE/preset-codex-1907-deep-theme.before"
/bin/cp "$PERSONAL_STATE/themes/preset-codex-1907-deep/assistant.png" \
  "$PERSONAL_STATE/preset-codex-1907-deep-assistant.before"
/bin/cp "$PERSONAL_STATE/themes/preset-codex-1907-deep/qq-show.png" \
  "$PERSONAL_STATE/preset-codex-1907-deep-qq-show.before"
ROLLBACK_IMAGE="$ROOT/presets/preset-codex-1907-deep/assistant.png"
if /usr/bin/cmp -s "$ROLLBACK_IMAGE" "$PERSONAL_STATE/preset-codex-1907-deep-assistant.before" ||
   /usr/bin/cmp -s "$ROLLBACK_IMAGE" "$PERSONAL_STATE/preset-codex-1907-deep-qq-show.before"; then
  printf 'Rollback fixture image must differ from the currently personalized assets.\n' >&2
  exit 1
fi
/usr/bin/chflags uchg "$PERSONAL_STATE/themes/preset-codex-1907-deep/theme.json"
if runtime_test_env HOME="$PERSONAL_HOME" \
  "$RUNTIME_TEST_ROOT/scripts/personalize-codex-2007-macos.sh" --status offline \
  --assistant "$ROLLBACK_IMAGE" --qq-show "$ROLLBACK_IMAGE" \
  --no-apply >/dev/null 2>&1; then
  /usr/bin/chflags nouchg "$PERSONAL_STATE/themes/preset-codex-1907-deep/theme.json"
  printf 'Codex 2007 personalization unexpectedly completed with an immutable config.\n' >&2
  exit 1
fi
/usr/bin/chflags nouchg "$PERSONAL_STATE/themes/preset-codex-1907-deep/theme.json"
/usr/bin/cmp -s "$PERSONAL_STATE/themes/preset-codex-1907-deep/theme.json" \
  "$PERSONAL_STATE/preset-codex-1907-deep-theme.before"
/usr/bin/cmp -s "$PERSONAL_STATE/themes/preset-codex-1907-deep/assistant.png" \
  "$PERSONAL_STATE/preset-codex-1907-deep-assistant.before"
/usr/bin/cmp -s "$PERSONAL_STATE/themes/preset-codex-1907-deep/qq-show.png" \
  "$PERSONAL_STATE/preset-codex-1907-deep-qq-show.before"
"$NODE" "$ROOT/scripts/codex-2007-personalization.mjs" \
  --themes-root "$PERSONAL_STATE/themes" --status online >/dev/null &
PERSONAL_PID_ONE="$!"
"$NODE" "$ROOT/scripts/codex-2007-personalization.mjs" \
  --themes-root "$PERSONAL_STATE/themes" --status busy >/dev/null &
PERSONAL_PID_TWO="$!"
wait "$PERSONAL_PID_ONE"
wait "$PERSONAL_PID_TWO"
"$NODE" -e '
  const fs = require("node:fs");
  const path = require("node:path");
  const profile = JSON.parse(fs.readFileSync(path.join(process.argv[1], "preset-codex-1907-deep", "theme.json"), "utf8")).profile;
  if (!["online", "busy"].includes(profile.status)) process.exit(1);
' "$PERSONAL_STATE/themes"
[ ! -e "$PERSONAL_STATE/themes/.codex-2007-personalization.lock" ]
[ -z "$(/usr/bin/find "$PERSONAL_STATE/themes" -type f \( -name '*.tmp' -o -name '*.rollback-*' \) -print -quit)" ]
/bin/ln -s "$ROOT/assets/portal-hero.png" "$PERSONAL_STATE/linked-assistant.png"
if "$NODE" "$ROOT/scripts/codex-2007-personalization.mjs" \
  --themes-root "$PERSONAL_STATE/themes" --assistant "$PERSONAL_STATE/linked-assistant.png" \
  >/dev/null 2>&1; then
  printf 'Codex 2007 personalization unexpectedly followed a symlinked input image.\n' >&2
  exit 1
fi
if runtime_test_env HOME="$PERSONAL_HOME" \
  "$RUNTIME_TEST_ROOT/scripts/personalize-codex-2007-macos.sh" --signature '' --no-apply >/dev/null 2>&1; then
  printf 'Codex 2007 personalization unexpectedly accepted an empty signature.\n' >&2
  exit 1
fi
/bin/mv "$PERSONAL_STATE/themes/preset-codex-1907-deep" \
  "$PERSONAL_STATE/themes/preset-codex-1907-deep-real"
/bin/ln -s preset-codex-1907-deep-real \
  "$PERSONAL_STATE/themes/preset-codex-1907-deep"
if runtime_test_env HOME="$PERSONAL_HOME" \
  "$RUNTIME_TEST_ROOT/scripts/personalize-codex-2007-macos.sh" --status online --no-apply >/dev/null 2>&1; then
  printf 'Codex 2007 personalization unexpectedly followed a symlinked preset directory.\n' >&2
  exit 1
fi
/bin/mv "$PERSONAL_STATE/themes" "$PERSONAL_STATE/themes-root-real"
/bin/ln -s themes-root-real "$PERSONAL_STATE/themes"
if "$NODE" "$ROOT/scripts/codex-2007-personalization.mjs" \
  --themes-root "$PERSONAL_STATE/themes" --status offline >/dev/null 2>&1; then
  printf 'Codex 2007 personalization unexpectedly followed a symlinked themes root.\n' >&2
  exit 1
fi

RUNTIME_HOME="$TMP/runtime-home"
RUNTIME_STATE_ROOT="$RUNTIME_HOME/Library/Application Support/CodexDreamSkinStudio"
RUNTIME_STATE="$RUNTIME_STATE_ROOT/state.json"
STATE_EVAL_MARKER="$TMP/state-eval-marker"
# State metadata is parsed as data and never evaluated as shell code, even when
# paths and version text contain quotes or command-substitution syntax.
EXPECTED_BUNDLE="$TMP/evil-root/Codex \"Skin\".app"
EXPECTED_EXE="$EXPECTED_BUNDLE/Contents/MacOS/ChatGPT"
EXPECTED_VERSION="1.1.2 \$(touch \"$STATE_EVAL_MARKER\") ; echo pwned"
EXPECTED_TEAM_ID="TEAM'ID"
/bin/mkdir -p "$RUNTIME_STATE_ROOT" "$EXPECTED_BUNDLE/Contents/MacOS"
/usr/bin/printf '#!/bin/bash\ntrue\n' > "$EXPECTED_EXE"
/bin/chmod +x "$EXPECTED_EXE"
"$NODE" -e '
  const fs = require("node:fs");
  const [file, codexBundle, codexExe, codexVersion, codexTeamId] = process.argv.slice(1);
  fs.writeFileSync(file, `${JSON.stringify({ codexBundle, codexExe, codexVersion, codexTeamId })}\n`);
' "$RUNTIME_STATE" "$EXPECTED_BUNDLE" "$EXPECTED_EXE" "$EXPECTED_VERSION" "$EXPECTED_TEAM_ID"
/bin/chmod 600 "$RUNTIME_STATE"
/usr/bin/env -u NODE -u NODE_VERSION HOME="$RUNTIME_HOME" /bin/bash -c '
  . "$1/scripts/common-macos.sh"
  NODE="$2"
  [ "$(state_field codexBundle)" = "$3" ]
  [ "$(state_field codexExe)" = "$4" ]
  [ "$(state_field codexVersion)" = "$5" ]
  [ "$(state_field codexTeamId)" = "$6" ]
' _ "$ROOT" "$NODE" "$EXPECTED_BUNDLE" "$EXPECTED_EXE" "$EXPECTED_VERSION" "$EXPECTED_TEAM_ID"
[ ! -e "$STATE_EVAL_MARKER" ] || {
  printf 'Runtime state values were evaluated as shell code.\n' >&2
  exit 1
}

# Caller-controlled Node and loader hooks must be cleared before any bundled
# Node invocation made through common-macos.sh.
HOOK_HOME="$TMP/hook-home"
HOOK_MARKER="$TMP/node-options-marker"
HOOK_FILE="$TMP/node-options-hook.cjs"
/bin/mkdir -p "$HOOK_HOME"
/usr/bin/printf '%s\n' \
  'require("node:fs").writeFileSync(process.env.DREAM_SKIN_HOOK_MARKER, "executed")' \
  > "$HOOK_FILE"
if /usr/bin/env HOME="$HOOK_HOME" DREAM_SKIN_HOOK_MARKER="$HOOK_MARKER" \
  NODE_OPTIONS="--require=$HOOK_FILE" /bin/bash -c '
    . "$1/scripts/common-macos.sh"
    "$2" -e "process.exit(0)"
  ' _ "$ROOT" "$NODE"; then :; else
  printf 'Sanitized Node invocation failed.\n' >&2
  exit 1
fi
[ ! -e "$HOOK_MARKER" ] || { printf 'NODE_OPTIONS hook executed.\n' >&2; exit 1; }

# The private lifecycle lock serializes start/pause/restore/install operations.
LOCK_HOME="$TMP/lock-home"
/bin/mkdir -p "$LOCK_HOME"
/usr/bin/env HOME="$LOCK_HOME" /bin/bash -c '
  . "$1/scripts/common-macos.sh"
  acquire_operation_lock
  /bin/bash -c '\''
    . "$1/scripts/common-macos.sh"
    acquire_operation_lock
    [ "$OPERATION_LOCK_HELD" = "borrowed" ]
    release_operation_lock
  '\'' _ "$1"
  /usr/bin/printf ready > "$2"
  while [ ! -e "$3" ]; do /bin/sleep 0.02; done
  release_operation_lock
' _ "$ROOT" "$TMP/lock-ready" "$TMP/lock-stop" &
DUMMY_PID="$!"
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -f "$TMP/lock-ready" ] && break; /bin/sleep 0.02; done
[ -f "$TMP/lock-ready" ] || { printf 'Lifecycle lock fixture did not start.\n' >&2; exit 1; }
if /usr/bin/env HOME="$LOCK_HOME" /bin/bash -c '
  . "$1/scripts/common-macos.sh"
  acquire_operation_lock
' _ "$ROOT" >/dev/null 2>&1; then
  printf 'Concurrent lifecycle operation unexpectedly acquired the lock.\n' >&2
  exit 1
fi
: > "$TMP/lock-stop"
wait "$DUMMY_PID"
DUMMY_PID=""
[ ! -e "$LOCK_HOME/Library/Application Support/CodexDreamSkinStudio/.operation-lock" ]

# Exact cleanup must reject a symlinked parent rather than traversing it.
REMOVE_HOME="$TMP/remove-home"
REMOVE_OUTSIDE="$TMP/remove-outside"
/bin/mkdir -p "$REMOVE_HOME" "$REMOVE_OUTSIDE/codex-dream-skin-studio"
: > "$REMOVE_OUTSIDE/keep-me"
/bin/ln -s "$REMOVE_OUTSIDE" "$REMOVE_HOME/.codex"
if /usr/bin/env HOME="$REMOVE_HOME" /bin/bash -c '
  . "$1/scripts/common-macos.sh"
  remove_exact_owned_tree "$INSTALL_ROOT" "$HOME/.codex/codex-dream-skin-studio" "$HOME/.codex"
' _ "$ROOT" >/dev/null 2>&1; then
  printf 'Cleanup unexpectedly traversed a symlinked .codex parent.\n' >&2
  exit 1
fi
[ -f "$REMOVE_OUTSIDE/keep-me" ]

# Legacy schema-4 records are recognized as managed transitions so pause will
# close and reopen Codex without the old debugging interface.
STOP_HOME="$TMP/stop-home"
STOP_STATE_ROOT="$STOP_HOME/Library/Application Support/CodexDreamSkinStudio"
/bin/mkdir -p "$STOP_STATE_ROOT"
"$NODE" -e '
  const fs = require("node:fs");
  const [file, node, injector] = process.argv.slice(1);
  fs.writeFileSync(file, `${JSON.stringify({
    schemaVersion: 4,
    injectorPid: 999999,
    injectorStartedAt: "dead",
    nodePath: node,
    injectorPath: injector,
  })}\n`);
' "$STOP_STATE_ROOT/state.json" "$NODE" "$ROOT/scripts/injector.mjs"
/bin/chmod 600 "$STOP_STATE_ROOT/state.json"
/usr/bin/env HOME="$STOP_HOME" NODE="$NODE" /bin/bash -c '
  . "$1/scripts/common-macos.sh"
  RUNTIME_NODE="$2"
  recorded_session_was_managed
' _ "$ROOT" "$NODE"

# Corrupt or structurally incomplete state must be preserved and fail closed;
# otherwise pause/restore could overwrite evidence while a watcher survives.
for state_payload in '{' '{}'; do
  /usr/bin/printf '%s\n' "$state_payload" > "$STOP_STATE_ROOT/state.json"
  /bin/cp "$STOP_STATE_ROOT/state.json" "$STOP_STATE_ROOT/state.original"
  /usr/bin/env HOME="$STOP_HOME" NODE="$NODE" /bin/bash -c '
    . "$1/scripts/common-macos.sh"
    RUNTIME_NODE="$2"
    if stop_recorded_controller 2>/dev/null; then exit 1; fi
  ' _ "$ROOT" "$NODE"
  /usr/bin/cmp -s "$STOP_STATE_ROOT/state.json" "$STOP_STATE_ROOT/state.original"
done

if /usr/bin/grep -R -n -E 'remote-debugging-port|--port|Page\.captureScreenshot|screenshot' \
  "$ROOT/scripts" >/dev/null; then
  printf 'Legacy TCP debugging or renderer-capture interfaces remain.\n' >&2
  exit 1
fi
for live_mutator in switch-theme-macos.sh load-image-theme-macos.sh customize-theme-macos.sh; do
  /usr/bin/grep -F -q 'recorded_controller_is_running' "$ROOT/scripts/$live_mutator" \
    || { printf '%s lacks the live --no-apply guard.\n' "$live_mutator" >&2; exit 1; }
done

# Bash %q must round-trip hostile launcher paths as one inert argument.
LAUNCHER_MARKER="$TMP/launcher-injection-marker"
MALICIOUS_PATH="$TMP/engine \$(touch '$LAUNCHER_MARKER') \`touch '$LAUNCHER_MARKER'\`;semi"
QUOTED_PATH="$(printf '%q' "$MALICIOUS_PATH")"
QUOTE_FIXTURE="$TMP/quote-fixture.sh"
/usr/bin/printf '#!/bin/bash\nexec /usr/bin/printf "%%s\\n" %s\n' "$QUOTED_PATH" > "$QUOTE_FIXTURE"
/bin/chmod 700 "$QUOTE_FIXTURE"
[ "$(/bin/bash "$QUOTE_FIXTURE")" = "$MALICIOUS_PATH" ]
[ ! -e "$LAUNCHER_MARKER" ] || { printf 'Launcher quoting executed hostile input.\n' >&2; exit 1; }

/bin/mkdir -p "$TMP/theme"
/bin/cp "$ROOT/assets/portal-hero.png" "$TMP/theme/background.png"
"$NODE" "$ROOT/scripts/write-theme.mjs" custom --output-dir "$TMP/theme" \
  --image background.png --name '测试主题' --tagline '测试口号' --quote 'TEST' \
  --accent '#11aa55' --secondary '#22bbcc' --highlight '#663399' >/dev/null
PAYLOAD_JSON="$("$NODE" "$ROOT/scripts/injector.mjs" --check-payload --theme-dir "$TMP/theme")"
"$NODE" -e '
  const theme = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
  if (theme.appearance !== "auto") process.exit(1);
  if (theme.art?.safeArea !== "auto" || theme.art?.taskMode !== "auto") process.exit(1);
  if (Object.hasOwn(theme.art, "focusX") || Object.hasOwn(theme.art, "focusY")) process.exit(1);
' "$TMP/theme/theme.json"
"$NODE" -e '
  const value = JSON.parse(process.argv[1]);
  if (!value.pass || value.imageBytes < 1) process.exit(1);
  if (value.artMetadata?.width !== 2168 || value.artMetadata?.height !== 725) process.exit(1);
  if (!value.artMetadata.wide || value.artMetadata.aspect !== "ultrawide") process.exit(1);
  if (!Number.isFinite(value.timings?.buildMs) || value.timings.buildMs < 0) process.exit(1);
' "$PAYLOAD_JSON"

/bin/mkdir -p "$TMP/explicit-theme"
/bin/cp "$ROOT/assets/portal-hero.png" "$TMP/explicit-theme/background.png"
"$NODE" "$ROOT/scripts/write-theme.mjs" custom --output-dir "$TMP/explicit-theme" \
  --image background.png --name '显式自适应主题' --appearance dark \
  --focus-x 0.12 --focus-y 0.88 --safe-area none --task-mode off >/dev/null
EXPLICIT_PAYLOAD_JSON="$(
  "$NODE" "$ROOT/scripts/injector.mjs" --check-payload --theme-dir "$TMP/explicit-theme"
)"
"$NODE" -e '
  const fs = require("fs");
  const theme = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  const payload = JSON.parse(process.argv[2]);
  if (theme.appearance !== "dark") process.exit(1);
  if (theme.art?.focusX !== 0.12 || theme.art?.focusY !== 0.88) process.exit(1);
  if (theme.art?.safeArea !== "none" || theme.art?.taskMode !== "off") process.exit(1);
  if (!payload.pass) process.exit(1);
' "$TMP/explicit-theme/theme.json" "$EXPLICIT_PAYLOAD_JSON"

assert_write_theme_rejected() {
  local label="$1"
  shift
  if "$NODE" "$ROOT/scripts/write-theme.mjs" custom --output-dir "$TMP/explicit-theme" \
    --image background.png "$@" >/dev/null 2>&1; then
    printf 'write-theme unexpectedly accepted invalid %s.\n' "$label" >&2
    exit 1
  fi
}
assert_write_theme_rejected appearance --appearance sepia
assert_write_theme_rejected safe-area --safe-area edge
assert_write_theme_rejected task-mode --task-mode fullscreen
assert_write_theme_rejected focus-x --focus-x -0.01
assert_write_theme_rejected focus-y --focus-y 1.01
assert_write_theme_rejected name-control --name $'unsafe\nname'
assert_write_theme_rejected tagline-control --tagline $'unsafe\rtagline'
assert_write_theme_rejected quote-control --quote $'unsafe\033quote'
CONTROL_IMAGE=$'unsafe\nimage.jpg'
/bin/cp "$TMP/explicit-theme/background.png" "$TMP/explicit-theme/$CONTROL_IMAGE"
if "$NODE" "$ROOT/scripts/write-theme.mjs" custom --output-dir "$TMP/explicit-theme" \
  --image "$CONTROL_IMAGE" >/dev/null 2>&1; then
  printf 'write-theme unexpectedly accepted a control-character image filename.\n' >&2
  exit 1
fi
/bin/rm -f "$TMP/explicit-theme/$CONTROL_IMAGE"

"$NODE" -e '
  const fs = require("fs");
  const path = require("path");
  const [source, root] = process.argv.slice(1);
  const cases = {
    appearance: (theme) => { theme.appearance = "sepia"; },
    "safe-area": (theme) => { theme.art.safeArea = "edge"; },
    "task-mode": (theme) => { theme.art.taskMode = "fullscreen"; },
    "focus-x": (theme) => { theme.art.focusX = -0.01; },
    "focus-y": (theme) => { theme.art.focusY = 1.01; },
    "name-control": (theme) => { theme.name = "unsafe\nname"; },
  };
  for (const [name, mutate] of Object.entries(cases)) {
    const target = path.join(root, name);
    fs.cpSync(source, target, { recursive: true });
    const configPath = path.join(target, "theme.json");
    const theme = JSON.parse(fs.readFileSync(configPath, "utf8"));
    mutate(theme);
    fs.writeFileSync(configPath, `${JSON.stringify(theme, null, 2)}\n`);
  }
' "$TMP/explicit-theme" "$TMP/invalid-payloads"
for invalid_case in appearance safe-area task-mode focus-x focus-y name-control; do
  if INVALID_OUTPUT="$(
    "$NODE" "$ROOT/scripts/injector.mjs" --check-payload \
      --theme-dir "$TMP/invalid-payloads/$invalid_case" 2>&1
  )"; then
    printf 'injector unexpectedly accepted invalid %s.\n' "$invalid_case" >&2
    exit 1
  fi
  [ "$INVALID_OUTPUT" = '[dream-skin] payload_check_failed' ] \
    || { printf 'Injector leaked dynamic validation details.\n' >&2; exit 1; }
done

/bin/mkdir -p "$TMP/missing-theme"
if MISSING_THEME_OUTPUT="$(
  "$NODE" "$ROOT/scripts/injector.mjs" --check-payload --theme-dir "$TMP/missing-theme" 2>&1
)"; then
  printf 'Explicit theme directory without theme.json unexpectedly passed.\n' >&2
  exit 1
fi
[ "$MISSING_THEME_OUTPUT" = '[dream-skin] payload_check_failed' ]

# A theme config or image symlink may resolve only inside its own theme root.
/bin/mkdir -p "$TMP/symlink-outside" "$TMP/symlink-image-theme" "$TMP/symlink-config-theme"
/bin/cp "$ROOT/assets/portal-hero.png" "$TMP/symlink-outside/background.png"
/usr/bin/printf '%s\n' \
  '{"schemaVersion":1,"id":"symlink-image","name":"Symlink image","image":"background.png"}' \
  > "$TMP/symlink-image-theme/theme.json"
/bin/ln -s "$TMP/symlink-outside/background.png" "$TMP/symlink-image-theme/background.png"
if SYMLINK_IMAGE_OUTPUT="$(
  "$NODE" "$ROOT/scripts/injector.mjs" --check-payload --theme-dir "$TMP/symlink-image-theme" 2>&1
)"; then
  printf 'Injector unexpectedly accepted a theme image symlink escaping its theme directory.\n' >&2
  exit 1
fi
[ "$SYMLINK_IMAGE_OUTPUT" = '[dream-skin] payload_check_failed' ]
/usr/bin/printf '%s\n' \
  '{"schemaVersion":1,"id":"symlink-config","name":"Symlink config","image":"background.png"}' \
  > "$TMP/symlink-outside/theme.json"
/bin/ln -s "$TMP/symlink-outside/theme.json" "$TMP/symlink-config-theme/theme.json"
if SYMLINK_CONFIG_OUTPUT="$(
  "$NODE" "$ROOT/scripts/injector.mjs" --check-payload --theme-dir "$TMP/symlink-config-theme" 2>&1
)"; then
  printf 'Injector unexpectedly accepted a theme config symlink escaping its theme directory.\n' >&2
  exit 1
fi
[ "$SYMLINK_CONFIG_OUTPUT" = '[dream-skin] payload_check_failed' ]

# Exercise the dimension limit through the complete payload loader, not only
# through the standalone metadata parser.
OVERSIZED_DIMENSION_THEME="$TMP/oversized-dimension-theme"
/bin/mkdir -p "$OVERSIZED_DIMENSION_THEME"
"$NODE" -e '
  const fs = require("node:fs");
  const file = process.argv[1];
  const value = Buffer.alloc(24);
  Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]).copy(value);
  value.writeUInt32BE(13, 8);
  value.write("IHDR", 12, "ascii");
  value.writeUInt32BE(16385, 16);
  value.writeUInt32BE(1, 20);
  fs.writeFileSync(file, value);
' "$OVERSIZED_DIMENSION_THEME/oversized.png"
/usr/bin/printf '%s\n' \
  '{"schemaVersion":1,"id":"oversized","name":"Oversized","image":"oversized.png"}' \
  > "$OVERSIZED_DIMENSION_THEME/theme.json"
if OVERSIZED_DIMENSION_OUTPUT="$(
  "$NODE" "$ROOT/scripts/injector.mjs" --check-payload \
    --theme-dir "$OVERSIZED_DIMENSION_THEME" 2>&1
)"; then
  printf 'Injector unexpectedly accepted an image over the dimension limit.\n' >&2
  exit 1
fi
[ "$OVERSIZED_DIMENSION_OUTPUT" = '[dream-skin] payload_check_failed' ]

# Sparse user-controlled art and decoration files over 16 MiB are rejected
# before unbounded reads or base64 conversion.
OVERSIZED_BYTES_THEME="$TMP/oversized-bytes-theme"
/bin/mkdir -p "$OVERSIZED_BYTES_THEME"
/bin/cp "$ROOT/assets/portal-hero.png" "$OVERSIZED_BYTES_THEME/background.png"
"$NODE" -e '
  const fs = require("node:fs");
  const fd = fs.openSync(process.argv[1], "w", 0o600);
  fs.ftruncateSync(fd, 16 * 1024 * 1024 + 1);
  fs.closeSync(fd);
' "$OVERSIZED_BYTES_THEME/assistant.png"
/usr/bin/printf '%s\n' \
  '{"schemaVersion":1,"id":"oversized-bytes","name":"Oversized","image":"background.png","mode":"deep","decorations":{"assistant":"assistant.png"}}' \
  > "$OVERSIZED_BYTES_THEME/theme.json"
if OVERSIZED_BYTES_OUTPUT="$(
  "$NODE" "$ROOT/scripts/injector.mjs" --check-payload \
    --theme-dir "$OVERSIZED_BYTES_THEME" 2>&1
)"; then
  printf 'Injector unexpectedly accepted an oversized user decoration.\n' >&2
  exit 1
fi
[ "$OVERSIZED_BYTES_OUTPUT" = '[dream-skin] payload_check_failed' ]

# reset-demo is restricted to its dedicated state directory and must never
# recursively delete an arbitrary caller-provided path.
RESET_FIXTURE="$TMP/Reset-Project"
/bin/mkdir -p "$RESET_FIXTURE/scripts"
/bin/cp "$ROOT/scripts/write-theme.mjs" "$RESET_FIXTURE/scripts/write-theme.mjs"
: > "$RESET_FIXTURE/keep-me"
RESET_PARENT_HOME="$TMP/reset-parent-home"
/bin/mkdir -p "$RESET_PARENT_HOME/Library/Application Support"
/bin/ln -s "$RESET_FIXTURE" \
  "$RESET_PARENT_HOME/Library/Application Support/CodexDreamSkinStudio"
if HOME="$RESET_PARENT_HOME" "$NODE" "$RESET_FIXTURE/scripts/write-theme.mjs" reset-demo \
  --output-dir "$RESET_PARENT_HOME/Library/Application Support/CodexDreamSkinStudio/theme" \
  >/dev/null 2>&1; then
  printf 'reset-demo unexpectedly traversed a symlinked state-root parent.\n' >&2
  exit 1
fi
[ -f "$RESET_FIXTURE/keep-me" ]
/bin/mkdir -p "$TMP/reset-home/Library/Application Support/CodexDreamSkinStudio"
/bin/ln -s "$RESET_FIXTURE" \
  "$TMP/reset-home/Library/Application Support/CodexDreamSkinStudio/theme"
if HOME="$TMP/reset-home" "$NODE" "$RESET_FIXTURE/scripts/write-theme.mjs" reset-demo \
  --output-dir "$TMP/reset-home/Library/Application Support/CodexDreamSkinStudio/theme" \
  >/dev/null 2>&1; then
  printf 'reset-demo unexpectedly accepted a symlink as its managed theme directory.\n' >&2
  exit 1
fi
[ -f "$RESET_FIXTURE/keep-me" ]
[ -L "$TMP/reset-home/Library/Application Support/CodexDreamSkinStudio/theme" ]

/bin/rm "$TMP/reset-home/Library/Application Support/CodexDreamSkinStudio/theme"
/bin/mkdir "$TMP/reset-home/Library/Application Support/CodexDreamSkinStudio/theme"
: > "$TMP/reset-home/Library/Application Support/CodexDreamSkinStudio/theme/keep-me"
/bin/mkdir "$TMP/reset-home/Library/Application Support/CodexDreamSkinStudio/theme/nested"
if HOME="$TMP/reset-home" "$NODE" "$RESET_FIXTURE/scripts/write-theme.mjs" reset-demo \
  --output-dir "$TMP/reset-home/Library/Application Support/CodexDreamSkinStudio/theme" \
  >/dev/null 2>&1; then
  printf 'reset-demo unexpectedly accepted nested content for recursive removal.\n' >&2
  exit 1
fi
[ -f "$TMP/reset-home/Library/Application Support/CodexDreamSkinStudio/theme/keep-me" ]
[ -d "$TMP/reset-home/Library/Application Support/CodexDreamSkinStudio/theme/nested" ]
/bin/rmdir "$TMP/reset-home/Library/Application Support/CodexDreamSkinStudio/theme/nested"

if HOME="$TMP/reset-home" "$NODE" "$RESET_FIXTURE/scripts/write-theme.mjs" reset-demo \
  --output-dir "$TMP/theme" >/dev/null 2>&1; then
  printf 'reset-demo unexpectedly accepted an arbitrary output directory.\n' >&2
  exit 1
fi
[ -d "$TMP/theme" ]

HOME="$TMP/reset-home" "$NODE" "$RESET_FIXTURE/scripts/write-theme.mjs" reset-demo \
  --output-dir "$TMP/reset-home/Library/Application Support/CodexDreamSkinStudio/theme" >/dev/null
[ ! -e "$TMP/reset-home/Library/Application Support/CodexDreamSkinStudio/theme" ]

CONFIG="$TMP/config.toml"
BACKUP="$TMP/theme-backup.json"
/usr/bin/printf '%s\n' \
  'model = "gpt-5"' \
  'project = "中文项目"' \
  '' \
  '[desktop]' \
  'appearanceTheme = "system"' \
  'appearanceDarkCodeThemeId = "vscode-dark"' \
  'keepMe = true' > "$CONFIG"
/bin/cp "$CONFIG" "$TMP/original.toml"
"$NODE" "$ROOT/scripts/theme-config.mjs" install "$CONFIG" "$BACKUP" >/dev/null
/usr/bin/cmp -s "$CONFIG" "$TMP/original.toml"
"$NODE" -e '
  const backup = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
  if (backup.values.appearanceTheme !== `appearanceTheme = "system"`) process.exit(1);
  if (backup.values.appearanceDarkCodeThemeId !== `appearanceDarkCodeThemeId = "vscode-dark"`) process.exit(1);
' "$BACKUP"
"$NODE" "$ROOT/scripts/theme-config.mjs" restore "$CONFIG" "$BACKUP" >/dev/null
/usr/bin/cmp -s "$CONFIG" "$TMP/original.toml"

assert_theme_config_restore_rejected() {
  local label="$1"
  local config="$2"
  local backup="$3"
  /bin/cp "$config" "$config.original"
  if "$NODE" "$ROOT/scripts/theme-config.mjs" restore "$config" "$backup" >/dev/null 2>&1; then
    printf 'theme-config unexpectedly accepted invalid %s backup.\n' "$label" >&2
    exit 1
  fi
  /usr/bin/cmp -s "$config" "$config.original"
  [ -e "$backup" ]
  [ ! -e "$config.dream-skin.lock" ]
}

MALICIOUS_BACKUP_CONFIG="$TMP/config-malicious-backup.toml"
/usr/bin/printf '%s\n' '[desktop]' 'keepMe = true' > "$MALICIOUS_BACKUP_CONFIG"
for backup_case in newline wrong-key unknown-key; do
  MALICIOUS_BACKUP="$TMP/theme-backup-$backup_case.json"
  "$NODE" -e '
    const fs = require("node:fs");
    const [file, configPath, kind] = process.argv.slice(1);
    const values = { appearanceTheme: null, appearanceDarkCodeThemeId: null };
    if (kind === "newline") values.appearanceTheme = `appearanceTheme = "dark"\nmodel = "unsafe"`;
    if (kind === "wrong-key") values.appearanceTheme = `model = "unsafe"`;
    if (kind === "unknown-key") values.unexpected = `unexpected = true`;
    fs.writeFileSync(file, `${JSON.stringify({
      schemaVersion: 1,
      platform: "darwin",
      configPath,
      values,
    }, null, 2)}\n`);
  ' "$MALICIOUS_BACKUP" "$MALICIOUS_BACKUP_CONFIG" "$backup_case"
  assert_theme_config_restore_rejected "$backup_case" \
    "$MALICIOUS_BACKUP_CONFIG" "$MALICIOUS_BACKUP"
  /bin/rm -f "$MALICIOUS_BACKUP"
done

NO_DESKTOP_CONFIG="$TMP/config-without-desktop.toml"
NO_DESKTOP_BACKUP="$TMP/theme-backup-without-desktop.json"
/usr/bin/printf '%s\n' 'model = "gpt-5"' 'keepMe = true' > "$NO_DESKTOP_CONFIG"
/bin/cp "$NO_DESKTOP_CONFIG" "$TMP/original-without-desktop.toml"
"$NODE" "$ROOT/scripts/theme-config.mjs" install "$NO_DESKTOP_CONFIG" "$NO_DESKTOP_BACKUP" >/dev/null
"$NODE" "$ROOT/scripts/theme-config.mjs" restore "$NO_DESKTOP_CONFIG" "$NO_DESKTOP_BACKUP" >/dev/null
/usr/bin/cmp -s "$NO_DESKTOP_CONFIG" "$TMP/original-without-desktop.toml"

INVALID_UTF_CONFIG="$TMP/config-invalid-utf8.toml"
INVALID_UTF_BACKUP="$TMP/config-invalid-utf8-backup.json"
/usr/bin/printf 'model = "gpt-5"\n# invalid: ' > "$INVALID_UTF_CONFIG"
/usr/bin/printf '\377\n' >> "$INVALID_UTF_CONFIG"
/bin/cp "$INVALID_UTF_CONFIG" "$TMP/original-invalid-utf8.toml"
if "$NODE" "$ROOT/scripts/theme-config.mjs" install \
  "$INVALID_UTF_CONFIG" "$INVALID_UTF_BACKUP" >/dev/null 2>&1; then
  printf 'theme-config unexpectedly accepted invalid UTF-8.\n' >&2
  exit 1
fi
/usr/bin/cmp -s "$INVALID_UTF_CONFIG" "$TMP/original-invalid-utf8.toml"
[ ! -e "$INVALID_UTF_BACKUP" ]
[ ! -e "$INVALID_UTF_CONFIG.dream-skin.lock" ]

assert_theme_config_install_rejected() {
  local label="$1"
  local config="$2"
  local backup="$3"
  /bin/cp "$config" "$config.original"
  if "$NODE" "$ROOT/scripts/theme-config.mjs" install "$config" "$backup" >/dev/null 2>&1; then
    printf 'theme-config unexpectedly accepted invalid %s config.\n' "$label" >&2
    exit 1
  fi
  /usr/bin/cmp -s "$config" "$config.original"
  [ ! -e "$backup" ]
  [ ! -e "$config.dream-skin.lock" ]
}

SYMLINK_CONFIG_TARGET="$TMP/config-symlink-target.toml"
SYMLINK_CONFIG_PATH="$TMP/config-symlink.toml"
/usr/bin/printf '%s\n' '[desktop]' 'appearanceTheme = "system"' > "$SYMLINK_CONFIG_TARGET"
/bin/cp "$SYMLINK_CONFIG_TARGET" "$SYMLINK_CONFIG_TARGET.original"
/bin/ln -s "$SYMLINK_CONFIG_TARGET" "$SYMLINK_CONFIG_PATH"
assert_theme_config_install_rejected config-symlink "$SYMLINK_CONFIG_PATH" \
  "$TMP/config-symlink-backup.json"
[ -L "$SYMLINK_CONFIG_PATH" ]
/usr/bin/cmp -s "$SYMLINK_CONFIG_TARGET" "$SYMLINK_CONFIG_TARGET.original"

NUL_CONFIG="$TMP/config-nul.toml"
/usr/bin/printf 'model = "gpt-5"\n\000' > "$NUL_CONFIG"
assert_theme_config_install_rejected nul "$NUL_CONFIG" "$TMP/config-nul-backup.json"

DUPLICATE_DESKTOP_CONFIG="$TMP/config-duplicate-desktop.toml"
/usr/bin/printf '%s\n' '[desktop]' 'keep = 1' '[desktop]' 'keep = 2' \
  > "$DUPLICATE_DESKTOP_CONFIG"
assert_theme_config_install_rejected duplicate-desktop "$DUPLICATE_DESKTOP_CONFIG" \
  "$TMP/config-duplicate-desktop-backup.json"

MULTILINE_CONFIG="$TMP/config-multiline.toml"
/usr/bin/printf '%s\n' 'note = """value' 'continued"""' '[desktop]' 'keep = true' \
  > "$MULTILINE_CONFIG"
assert_theme_config_install_rejected multiline "$MULTILINE_CONFIG" \
  "$TMP/config-multiline-backup.json"

MULTILINE_ARRAY_CONFIG="$TMP/config-multiline-array.toml"
/usr/bin/printf '%s\n' '[desktop]' 'rows = [' '  ["one", "two"],' ']' \
  'appearanceTheme = "system"' > "$MULTILINE_ARRAY_CONFIG"
assert_theme_config_install_rejected multiline-array "$MULTILINE_ARRAY_CONFIG" \
  "$TMP/config-multiline-array-backup.json"

CRLF_CONFIG="$TMP/config-crlf.toml"
CRLF_BACKUP="$TMP/config-crlf-backup.json"
/usr/bin/printf '\357\273\277model = "gpt-5"\r\nproject = "中文项目"\r\n\r\n[desktop]\r\nappearanceTheme = "system"\r\n' \
  > "$CRLF_CONFIG"
/bin/cp "$CRLF_CONFIG" "$TMP/original-crlf.toml"
"$NODE" "$ROOT/scripts/theme-config.mjs" install "$CRLF_CONFIG" "$CRLF_BACKUP" >/dev/null
"$NODE" "$ROOT/scripts/theme-config.mjs" restore "$CRLF_CONFIG" "$CRLF_BACKUP" >/dev/null
/usr/bin/cmp -s "$CRLF_CONFIG" "$TMP/original-crlf.toml"

/usr/bin/env -u HOME /bin/bash -c '. "$1/scripts/common-macos.sh"; [ -n "$HOME" ] && [ "$SKIN_VERSION" = "1.8.0" ]' _ "$ROOT"
DOCTOR_HOME="$TMP/doctor-home"
DOCTOR_THEME="$DOCTOR_HOME/Library/Application Support/CodexDreamSkinStudio/theme"
/bin/mkdir -p "$DOCTOR_HOME/.codex" "$DOCTOR_THEME"
/bin/cp -R "$ROOT/presets/preset-midnight-aurora/." "$DOCTOR_THEME/"
/usr/bin/printf '%s\n' 'model = "gpt-5"' > "$DOCTOR_HOME/.codex/config.toml"
DOCTOR_OUTPUT="$TMP/doctor-output.json"
DOCTOR_ERROR="$TMP/doctor-error.log"
DOCTOR_MISSING_APP="$TMP/doctor-missing-app.expected"
/usr/bin/printf '%s\n' \
  'Codex Dream Skin Studio: Could not find the official Codex app bundle (com.openai.codex).' \
  > "$DOCTOR_MISSING_APP"
DOCTOR_STATUS=0
/usr/bin/env -u CODEX_APP_BUNDLE HOME="$DOCTOR_HOME" \
  "$ROOT/scripts/doctor-macos.sh" >"$DOCTOR_OUTPUT" 2>"$DOCTOR_ERROR" \
  || DOCTOR_STATUS="$?"
case "$DOCTOR_STATUS" in
  0)
    [ ! -s "$DOCTOR_ERROR" ] || {
      /bin/cat "$DOCTOR_ERROR" >&2
      exit 1
    }
    "$NODE" -e '
      const value = JSON.parse(require("node:fs").readFileSync(process.argv[1], "utf8"));
      if (value.pass !== true || value.officialAppSignatureValid !== true || value.transport !== "pipe") {
        process.exit(1);
      }
    ' "$DOCTOR_OUTPUT"
    ;;
  1)
    [ ! -s "$DOCTOR_OUTPUT" ] && /usr/bin/cmp -s "$DOCTOR_ERROR" "$DOCTOR_MISSING_APP" || {
      /bin/cat "$DOCTOR_ERROR" >&2
      exit 1
    }
    ;;
  *)
    /bin/cat "$DOCTOR_ERROR" >&2
    exit 1
    ;;
esac

printf 'PASS: syntax, payload, bundled presets, preset seeding, runtime-state safety, custom-theme, config round-trips, HOME recovery, signature, and fail-closed doctor checks.\n'
