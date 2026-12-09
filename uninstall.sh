#!/bin/bash
# inbox-exec 卸载脚本（macOS）
# 只移除：init.lua 里的托管段、~/.hammerspoon/inbox-exec.lua、信箱目录、登录项。
# Hammerspoon 本体和你的其他 Hammerspoon 配置一律不动。
set -euo pipefail

HS_DIR="$HOME/.hammerspoon"
INIT_LUA="$HS_DIR/init.lua"
EXEC_ROOT="${INBOX_EXEC_ROOT:-$HOME/inbox-exec}"
MARK_BEGIN="-- >>> inbox-exec managed >>>"
MARK_END="-- <<< inbox-exec managed <<<"

echo "== inbox-exec uninstaller =="

if [ -f "$INIT_LUA" ]; then
  cp "$INIT_LUA" "$INIT_LUA.bak-inbox-exec-uninstall-$(date +%Y%m%d%H%M%S)"
  awk -v b="$MARK_BEGIN" -v e="$MARK_END" '
    $0 == b { skip = 1; next }
    $0 == e { skip = 0; next }
    !skip { print }
  ' "$INIT_LUA" > "$INIT_LUA.tmp" && mv "$INIT_LUA.tmp" "$INIT_LUA"
  echo "已移除 init.lua 中的托管段（原文件已备份）。"
fi

rm -f "$HS_DIR/inbox-exec.lua"
echo "已删除 $HS_DIR/inbox-exec.lua 。"

osascript -e 'tell application "System Events" to delete login item "Hammerspoon"' >/dev/null 2>&1 || true

if [ -d "$EXEC_ROOT" ]; then
  rm -rf "$EXEC_ROOT"
  echo "已删除信箱目录 $EXEC_ROOT（含 inbox/done/out 与日志）。"
fi

echo "卸载完成。Hammerspoon 本体未动；如需让改动立即生效，请重载或重启 Hammerspoon。"
