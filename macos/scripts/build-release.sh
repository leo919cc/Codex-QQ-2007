#!/bin/bash

set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
REPO_ROOT="$(/usr/bin/git -C "$ROOT" rev-parse --show-toplevel 2>/dev/null)" || {
  /usr/bin/printf 'Release builds require a Git worktree.\n' >&2
  exit 1
}
[ "$ROOT" = "$REPO_ROOT/macos" ] || {
  /usr/bin/printf 'Expected the engine at %s/macos, found %s.\n' "$REPO_ROOT" "$ROOT" >&2
  exit 1
}

# The archive is built from HEAD, never from the ambient working directory.
# Requiring a clean tracked tree keeps the tested commit and packaged commit
# identical while still allowing unrelated untracked local files to exist.
if ! /usr/bin/git -C "$REPO_ROOT" diff --quiet --exit-code -- || \
   ! /usr/bin/git -C "$REPO_ROOT" diff --cached --quiet --exit-code --; then
  /usr/bin/printf 'Refusing release: commit or stash tracked changes first.\n' >&2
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
  /usr/bin/printf 'Refusing release: the allowlisted source contains a symlink or submodule.\n' >&2
  exit 1
fi

RELEASE_DIR="$ROOT/release"
TMP="$(/usr/bin/mktemp -d /tmp/codex-dream-skin-release.XXXXXX)"
trap '/bin/rm -rf "$TMP"' EXIT
SOURCE_ROOT="$TMP/source"
PACKAGE_ROOT="$TMP/codex-dream-skin-studio"
/bin/mkdir -p "$SOURCE_ROOT" "$PACKAGE_ROOT"
/usr/bin/git -C "$REPO_ROOT" archive --format=tar HEAD -- "${RELEASE_SOURCE_PATHS[@]}" | \
  /usr/bin/tar -xf - -C "$SOURCE_ROOT"
SOURCE_MACOS="$SOURCE_ROOT/macos"
VERSION="$(/usr/bin/tr -d '[:space:]' < "$SOURCE_MACOS/VERSION")"
[ -n "$VERSION" ] || {
  /usr/bin/printf 'Tracked VERSION is empty.\n' >&2
  exit 1
}
ARCHIVE="$RELEASE_DIR/codex-dream-skin-studio-v$VERSION.zip"

if [ "${1:-}" != "--skip-tests" ]; then "$SOURCE_MACOS/tests/run-tests.sh"; fi

/bin/mkdir -p "$RELEASE_DIR"
/bin/cp -R "$SOURCE_MACOS/." "$PACKAGE_ROOT/"

# The macOS tree is also published as a standalone ZIP. Bundle prompt guides
# and their referenced images, then translate repository paths for this root.
"$SOURCE_MACOS/scripts/prepare-standalone-docs.sh" "$PACKAGE_ROOT"
rewrite_standalone_links() {
  local file="$1"
  local temporary="${file}.standalone"
  /usr/bin/sed \
    -e 's#\.\./docs/#docs/#g' \
    -e 's#\.\./windows/#https://github.com/Fei-Away/Codex-Dream-Skin/tree/main/windows/#g' \
    "$file" > "$temporary"
  /bin/mv "$temporary" "$file"
}
rewrite_standalone_links "$PACKAGE_ROOT/README.md"
PRESET_README="$PACKAGE_ROOT/presets/README.md"
if [ -f "$PRESET_README" ]; then
  temporary="${PRESET_README}.standalone"
  /usr/bin/sed -e 's#\.\./\.\./docs/#../docs/#g' "$PRESET_README" > "$temporary"
  /bin/mv "$temporary" "$PRESET_README"
fi
/usr/bin/find "$PACKAGE_ROOT" -type f \( -name '.DS_Store' -o -name '._*' \) -delete
/bin/chmod 755 "$PACKAGE_ROOT"/*.command
/bin/chmod 755 "$PACKAGE_ROOT"/scripts/*.sh "$PACKAGE_ROOT"/tests/*.sh
/bin/rm -f "$ARCHIVE"
COPYFILE_DISABLE=1 /usr/bin/ditto -c -k --keepParent --norsrc --noextattr \
  "$PACKAGE_ROOT" "$ARCHIVE"
SHA256="$(/usr/bin/shasum -a 256 "$ARCHIVE" | /usr/bin/awk '{print $1}')"
/usr/bin/printf '%s  %s\n' "$SHA256" "$(basename "$ARCHIVE")" > "$RELEASE_DIR/SHA256SUMS.txt"
/usr/bin/printf 'Created %s\nSHA-256 %s\n' "$ARCHIVE" "$SHA256"
