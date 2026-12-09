#!/usr/bin/env bash
# t06 — 不该被执行的文件
#
# 三个子用例：
#   A. 非 .sh 文件：投一个 .txt，内容是一条会留下痕迹的命令。断言观察
#      窗口内它仍留在 inbox、痕迹文件没有出现、out 里没有它的日志。
#   B. 隐藏文件（点开头 .*.sh）：断言同样被忽略、留在 inbox。
#   C. 空的 .sh 文件：它不得堵队列、不得以非零码结束。参考实现的真实
#      行为是「当作空脚本执行、exit=0 后移入 done」，另一种实现若选择
#      直接忽略（留在 inbox）也可接受——本用例只断言队列健康与无
#      非零记录，不对这两种合理行为做裁决。
set -u
. "$(dirname "$0")/lib.sh"

# --- A. 非 .sh 文件 ---
TXT="$(make_name t06).txt"
SIDE_EFFECT="$TEST_TMP/t06-should-not-exist"
drop_file "$TXT" "touch $SIDE_EFFECT"
sleep "$TEST_SETTLE"
if [ -f "$INBOX_DIR/$TXT" ] && [ ! -e "$SIDE_EFFECT" ] && [ ! -f "$OUT_DIR/${TXT%.txt}.log" ]; then
  pass "非 .sh 文件被忽略（仍在 inbox、无执行痕迹）"
else
  fail "非 .sh 文件疑似被执行或被移走（side_effect=$([ -e "$SIDE_EFFECT" ] && echo yes || echo no)）"
fi
rm -f "$INBOX_DIR/$TXT"

# --- B. 隐藏 .sh 文件 ---
HIDDEN=".$(make_name t06h).sh"
drop_file "$HIDDEN" "#!/bin/bash
touch $SIDE_EFFECT"
sleep "$TEST_SETTLE"
if [ -f "$INBOX_DIR/$HIDDEN" ] && [ ! -e "$SIDE_EFFECT" ]; then
  pass "隐藏 .sh 文件被忽略（仍在 inbox、无执行痕迹）"
else
  fail "隐藏 .sh 文件疑似被执行或被移走"
fi
rm -f "$INBOX_DIR/$HIDDEN"

# --- C. 空 .sh 文件不堵队列 ---
EMPTY="$(make_name t06empty).sh"
printf '' > "$TEST_TMP/empty.tmp"
mv "$TEST_TMP/empty.tmp" "$INBOX_DIR/$EMPTY"

MARKER="$(make_name t06marker).sh"
drop_script "$MARKER" "#!/bin/bash
echo queue-alive-after-empty"
if wait_until "$TEST_WAIT_NORMAL" exec_done_is "$MARKER" 0; then
  pass "空文件之后队列健康，标记脚本正常完成"
else
  fail "空文件之后标记脚本未完成（队列疑似被空文件堵住）"
fi

bad="$(grep -F "done $EMPTY exit=" "$EXEC_LOG" 2>/dev/null | grep -vc "exit=0" || true)"
if [ "${bad:-0}" -eq 0 ]; then
  pass "空文件无非零退出记录（被忽略或以 exit=0 执行均可）"
else
  fail "空文件出现非零退出记录"
fi

test_result
