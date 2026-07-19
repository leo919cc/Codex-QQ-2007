#!/bin/bash

set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
REPO_ROOT="$(/usr/bin/git -C "$ROOT" rev-parse --show-toplevel 2>/dev/null)" || {
  /usr/bin/printf 'Client release builds require a Git worktree.\n' >&2
  exit 1
}
[ "$ROOT" = "$REPO_ROOT/macos" ] || {
  /usr/bin/printf 'Expected the engine at %s/macos, found %s.\n' "$REPO_ROOT" "$ROOT" >&2
  exit 1
}
if ! /usr/bin/git -C "$REPO_ROOT" diff --quiet --exit-code -- || \
   ! /usr/bin/git -C "$REPO_ROOT" diff --cached --quiet --exit-code --; then
  /usr/bin/printf 'Refusing client release: commit or stash tracked changes first.\n' >&2
  exit 1
fi

RELEASE_SOURCE_PATHS=(
  macos docs/CODEX-1907.md NOTICE.md README.md .gitignore
  .github/workflows/ci.yml
)
for source_path in "${RELEASE_SOURCE_PATHS[@]}"; do
  /usr/bin/git -C "$REPO_ROOT" cat-file -e "HEAD:$source_path" 2>/dev/null || {
    /usr/bin/printf 'Required release source is not tracked at HEAD: %s\n' "$source_path" >&2
    exit 1
  }
done
if /usr/bin/git -C "$REPO_ROOT" ls-tree -r HEAD -- "${RELEASE_SOURCE_PATHS[@]}" | \
   /usr/bin/grep -Eq '^(120000|160000) '; then
  /usr/bin/printf 'Refusing client release: the allowlisted source contains a symlink or submodule.\n' >&2
  exit 1
fi

OUTPUT="${1:-$HOME/Desktop/Codex 主题编辑器.zip}"
TMP="$(/usr/bin/mktemp -d /tmp/codex-dream-client.XXXXXX)"
SOURCE_ROOT="$TMP/source"
CLIENT_ROOT="$TMP/Codex 主题编辑器"
ENGINE="$CLIENT_ROOT/.codex-dream-skin-studio"
trap '/bin/rm -rf "$TMP"' EXIT
/bin/mkdir -p "$SOURCE_ROOT" "$ENGINE"
/usr/bin/git -C "$REPO_ROOT" archive --format=tar HEAD -- "${RELEASE_SOURCE_PATHS[@]}" | \
  /usr/bin/tar -xf - -C "$SOURCE_ROOT"
SOURCE_MACOS="$SOURCE_ROOT/macos"
VERSION="$(/usr/bin/tr -d '[:space:]' < "$SOURCE_MACOS/VERSION")"
[ -n "$VERSION" ] || {
  /usr/bin/printf 'Tracked VERSION is empty.\n' >&2
  exit 1
}

"$SOURCE_MACOS/tests/run-tests.sh"
/bin/cp -R "$SOURCE_MACOS/." "$ENGINE/"

# Keep the customer ZIP self-contained: bundle prompt docs and referenced
# images, then translate repository paths for the hidden standalone engine.
"$SOURCE_MACOS/scripts/prepare-standalone-docs.sh" "$ENGINE"
STANDALONE_README="$ENGINE/README.md"
if [ -f "$STANDALONE_README" ]; then
  temporary="${STANDALONE_README}.standalone"
  /usr/bin/sed \
    -e 's#\.\./docs/#docs/#g' \
    -e 's#\.\./windows/#https://github.com/Fei-Away/Codex-Dream-Skin/tree/main/windows/#g' \
    "$STANDALONE_README" > "$temporary"
  /bin/mv "$temporary" "$STANDALONE_README"
fi
PRESET_README="$ENGINE/presets/README.md"
if [ -f "$PRESET_README" ]; then
  temporary="${PRESET_README}.standalone"
  /usr/bin/sed -e 's#\.\./\.\./docs/#../docs/#g' "$PRESET_README" > "$temporary"
  /bin/mv "$temporary" "$PRESET_README"
fi

/usr/bin/printf '%s\n' \
  '#!/bin/bash' \
  'set -euo pipefail' \
  'ROOT="$(cd "$(dirname "$0")" && pwd -P)"' \
  'exec "$ROOT/.codex-dream-skin-studio/scripts/install-dream-skin-macos.sh"' \
  > "$CLIENT_ROOT/安装 Codex 主题编辑器.command"

/usr/bin/printf '%s\n' \
  "Codex 主题编辑器 $VERSION" \
  '' \
  '推荐方式：把这个完整 ZIP、你喜欢的图片和“给 Codex 的部署提示词.md”一起发给自己的 Codex。' \
  '' \
  '手动方式：双击“安装 Codex 主题编辑器.command”。安装完成后，桌面会出现启动、定制、验证和恢复四个入口。' \
  '' \
  '不要只复制图片或 CSS。隐藏目录 .codex-dream-skin-studio 是完整运行引擎，请勿删除。' \
  > "$CLIENT_ROOT/使用说明.txt"

/bin/cp "$SOURCE_MACOS/CLIENT_DEPLOY_PROMPT.md" "$CLIENT_ROOT/给 Codex 的部署提示词.md"
/bin/chmod 755 "$CLIENT_ROOT/安装 Codex 主题编辑器.command"
/bin/chmod 755 "$ENGINE"/*.command "$ENGINE"/scripts/*.sh "$ENGINE"/tests/*.sh
/usr/bin/find "$CLIENT_ROOT" -type f \( -name '.DS_Store' -o -name '._*' \) -delete
/bin/mkdir -p "$(dirname "$OUTPUT")"
/bin/rm -f "$OUTPUT"
COPYFILE_DISABLE=1 /usr/bin/ditto -c -k --keepParent --norsrc --noextattr "$CLIENT_ROOT" "$OUTPUT"
SHA256="$(/usr/bin/shasum -a 256 "$OUTPUT" | /usr/bin/awk '{print $1}')"
/usr/bin/printf 'Created %s\nSHA-256 %s\n' "$OUTPUT" "$SHA256"
