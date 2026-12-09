#!/bin/bash
# inbox-exec 安装脚本（macOS）
# 做四件事：装 Hammerspoon → 把执行器并入 ~/.hammerspoon/init.lua（托管段）
#           → 建好信箱目录 → 设开机自启并启动 Hammerspoon。
# 已有 Hammerspoon 配置不会被覆盖：只追加/更新带标记的托管段，改前先备份。
set -euo pipefail

HS_APP="/Applications/Hammerspoon.app"
HS_DIR="$HOME/.hammerspoon"
INIT_LUA="$HS_DIR/init.lua"
MODULE_SRC="$(cd "$(dirname "$0")" && pwd)/hammerspoon/inbox-exec.lua"
EXEC_ROOT="${INBOX_EXEC_ROOT:-$HOME/inbox-exec}"
MARK_BEGIN="-- >>> inbox-exec managed >>>"
MARK_END="-- <<< inbox-exec managed <<<"
HS_VERSION="1.1.1"
HS_URL="https://github.com/Hammerspoon/hammerspoon/releases/download/${HS_VERSION}/Hammerspoon-${HS_VERSION}.zip"

echo "== inbox-exec installer =="

# ---------- 1. 安装 Hammerspoon ----------
if [ -d "$HS_APP" ]; then
  echo "[1/4] Hammerspoon 已安装，跳过。"
else
  echo "[1/4] 安装 Hammerspoon ${HS_VERSION} ..."
  if command -v brew >/dev/null 2>&1; then
    brew install --cask hammerspoon
  else
    TMPD="$(mktemp -d)"
    curl -fL "$HS_URL" -o "$TMPD/hammerspoon.zip"
    ditto -x -k "$TMPD/hammerspoon.zip" "$TMPD/unzipped"
    cp -R "$TMPD/unzipped/Hammerspoon.app" "/Applications/"
    rm -rf "$TMPD"
  fi
fi

# ---------- 2. 并入 init.lua（托管段） ----------
echo "[2/4] 写入 Hammerspoon 配置 ..."
mkdir -p "$HS_DIR"
cp "$MODULE_SRC" "$HS_DIR/inbox-exec.lua"
touch "$INIT_LUA"
cp "$INIT_LUA" "$INIT_LUA.bak-inbox-exec-$(date +%Y%m%d%H%M%S)"
# 先删掉旧托管段（如果有），再追加新段，保证重复安装幂等
awk -v b="$MARK_BEGIN" -v e="$MARK_END" '
  $0 == b { skip = 1; next }
  $0 == e { skip = 0; next }
  !skip { print }
' "$INIT_LUA" > "$INIT_LUA.tmp" && mv "$INIT_LUA.tmp" "$INIT_LUA"
{
  echo "$MARK_BEGIN"
  echo 'dofile(hs.configdir .. "/inbox-exec.lua")'
  echo "$MARK_END"
} >> "$INIT_LUA"

# ---------- 3. 建信箱目录 ----------
echo "[3/4] 创建信箱目录 $EXEC_ROOT ..."
mkdir -p "$EXEC_ROOT/inbox" "$EXEC_ROOT/done" "$EXEC_ROOT/out"

# ---------- 4. 开机自启 + 启动 ----------
echo "[4/4] 设置开机自启并启动 Hammerspoon ..."
osascript -e 'tell application "System Events" to make login item at end with properties {path:"/Applications/Hammerspoon.app", hidden:false}' >/dev/null 2>&1 || \
  echo "  （登录项设置失败，可在 Hammerspoon 偏好里手动勾选 Launch at login）"
open -a Hammerspoon || true

cat <<'EOF'

安装完成。还差最后一步，必须由你本人在系统设置里点（macOS 的规定，
任何软件都替不了）：给 Hammerspoon「辅助功能」授权——执行器靠它才能
在后台运行。设置页已经为你打开，找到 Hammerspoon 并打开开关即可。

用法：把 .sh 脚本放进 ~/inbox-exec/inbox/，它会自动执行，
输出在 ~/inbox-exec/out/<同名>.log，脚本原件归档到 ~/inbox-exec/done/，
总账在 ~/inbox-exec/executor.log。
EOF

# 打开辅助功能设置页（点不了的那一步，至少把门给你开好）
open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility" || true
