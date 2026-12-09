#!/usr/bin/env bash
# t01 — 正常脚本执行与输出回读
#
# 投一个会打印唯一令牌（stdout 与 stderr 各一行）的脚本，断言：
#   1. executor.log 记到 done 且 exit=0；
#   2. out/<名>.log 里能回读到 stdout 与 stderr 的内容；
#   3. 脚本原文被移入 done/ 留档。
set -u
. "$(dirname "$0")/lib.sh"

NAME="$(make_name t01).sh"
BASE="${NAME%.sh}"
TOKEN="INBOXEXEC_T01_$RUN_ID"

drop_script "$NAME" "#!/bin/bash
echo $TOKEN
echo t01-stderr-line >&2"

if wait_until "$TEST_WAIT_NORMAL" exec_done_is "$NAME" 0; then
  pass "executor.log 记录 done $NAME exit=0"
else
  fail "等待 $TEST_WAIT_NORMAL 秒未见 done $NAME exit=0"
fi

if [ -f "$OUT_DIR/$BASE.log" ] && grep -Fq "$TOKEN" "$OUT_DIR/$BASE.log"; then
  pass "out/$BASE.log 回读到 stdout 令牌"
else
  fail "out/$BASE.log 缺失或不含 stdout 令牌"
fi

if [ -f "$OUT_DIR/$BASE.log" ] && grep -Fq "t01-stderr-line" "$OUT_DIR/$BASE.log"; then
  pass "out/$BASE.log 回读到 stderr 内容"
else
  fail "out/$BASE.log 不含 stderr 内容（stderr 应与 stdout 一并落盘）"
fi

if [ -f "$DONE_DIR/$NAME" ]; then
  pass "脚本原文已移入 done/ 留档"
else
  fail "done/$NAME 不存在（执行后应移入 done 留档）"
fi

test_result
