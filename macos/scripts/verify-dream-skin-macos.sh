#!/bin/bash

# Verification is intentionally metadata-only. The controller already runs a
# privacy-safe renderer verification and records only its boolean result.

set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd -P)/common-macos.sh"

[ "$#" -eq 0 ] || fail "Verification no longer captures renderer content or accepts arguments."
exec "$SCRIPT_DIR/doctor-macos.sh" --require-live
