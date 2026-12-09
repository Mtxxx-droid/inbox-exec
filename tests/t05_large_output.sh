#!/usr/bin/env bash
# t05 — 大输出脚本
#
# 投一个打印 TEST_BIG_LINES 行（默认 20000 行）的脚本，断言：
#   1. 正常完成 exit=0（大输出不拖垮执行器）；
#   2. out 日志包含第一行、最后一行与结束令牌，且总行数不少于
#      输出行数（流式落盘没有丢块）。
set -u
. "$(dirname "$0")/lib.sh"

LINES="${TEST_BIG_LINES:-20000}"
NAME="$(make_name t05).sh"
BASE="${NAME%.sh}"
TOKEN="INBOXEXEC_T05_DONE_$RUN_ID"

BODY='#!/bin/bash
i=1
while [ $i -le __N__ ]; do echo "line $i"; i=$((i + 1)); done
echo __TOKEN__'
BODY="${BODY//__N__/$LINES}"
BODY="${BODY//__TOKEN__/$TOKEN}"

drop_script "$NAME" "$BODY"

if wait_until "$TEST_WAIT_LONG" exec_done_is "$NAME" 0; then
  pass "大输出脚本以 exit=0 完成"
else
  fail "大输出脚本未在 $TEST_WAIT_LONG 秒内以 exit=0 完成"
  test_result
fi

LOG="$OUT_DIR/$BASE.log"
if [ -f "$LOG" ] && grep -Fq "line 1" "$LOG" && grep -Fq "line $LINES" "$LOG" && grep -Fq "$TOKEN" "$LOG"; then
  pass "out 日志包含首行、末行与结束令牌"
else
  fail "out 日志缺首行/末行/结束令牌（输出可能丢失）"
fi

count="$(wc -l < "$LOG" | tr -d ' ')"
if [ "$count" -ge "$LINES" ]; then
  pass "out 日志行数 $count ≥ 输出行数 $LINES"
else
  fail "out 日志行数 $count < 输出行数 $LINES（流式落盘丢块）"
fi

test_result
