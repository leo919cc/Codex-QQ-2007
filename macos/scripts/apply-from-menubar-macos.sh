#!/bin/bash

set +e
umask 077
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"

notify() {
  /usr/bin/osascript - "$1" >/dev/null 2>&1 <<'APPLESCRIPT' || true
on run argv
  display notification (item 1 of argv) with title "Codex Dream Skin"
end run
APPLESCRIPT
}

alert() {
  /usr/bin/osascript - "$1" >/dev/null 2>&1 <<'APPLESCRIPT' || true
on run argv
  display alert "Codex Dream Skin" message (item 1 of argv)
end run
APPLESCRIPT
}

if ! /usr/bin/osascript >/dev/null 2>&1 <<'APPLESCRIPT'; then
display dialog "应用当前皮肤？Codex 将通过私有管道安全重启。" buttons {"取消", "应用"} default button "应用" with title "Codex Dream Skin"
APPLESCRIPT
  exit 0
fi

notify "正在启动私有皮肤会话…"
if "$SCRIPT_DIR/start-dream-skin-macos.sh" --restart-existing >/dev/null 2>&1; then
  notify "完成：皮肤已应用"
  exit 0
fi
alert "应用失败。Codex 未被留在调试模式；请运行 Verify 查看安全状态。"
exit 1
