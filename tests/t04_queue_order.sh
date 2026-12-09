#!/usr/bin/env bash
# t04 — 执行中追加投递的排队行为（串行验证）
#
# 先投慢脚本 A（sleep 10），确认它开始执行后立刻投脚本 B，断言：
#   1. A、B 都以 exit=0 完成；
#   2. executor.log 中顺序为 start A → done A → start B → done B，
#      即 B 没有和 A 并发，是等 A 结束后才开始的。
set -u
. "$(dirname "$0")/lib.sh"

A="$(make_name t04a).sh"
B="$(make_name t04b).sh"

drop_script "$A" "#!/bin/bash
sleep 10
echo A-finished"

if ! wait_until "$TEST_WAIT_NORMAL" exec_started "$A"; then
  fail "慢脚本 A 在 $TEST_WAIT_NORMAL 秒内未开始执行，后续断言无意义"
  test_result
fi
pass "慢脚本 A 已开始执行"

drop_script "$B" "#!/bin/bash
echo B-ran"

ok=1
wait_until "$TEST_WAIT_LONG" exec_done_is "$A" 0 || ok=0
wait_until "$TEST_WAIT_LONG" exec_done_is "$B" 0 || ok=0
if [ "$ok" -eq 1 ]; then
  pass "A、B 均以 exit=0 完成"
else
  fail "A 或 B 未在上限内以 exit=0 完成"
  test_result
fi

sa="$(log_line_no "start $A")"
da="$(log_line_no "done $A exit=0")"
sb="$(log_line_no "start $B")"
db="$(log_line_no "done $B exit=0")"
if [ -n "$sa" ] && [ -n "$da" ] && [ -n "$sb" ] && [ -n "$db" ] \
   && [ "$sa" -lt "$da" ] && [ "$da" -le "$sb" ] && [ "$sb" -lt "$db" ]; then
  pass "日志顺序为 start A → done A → start B → done B（严格串行）"
else
  fail "日志顺序异常（sa=$sa da=$da sb=$sb db=$db），疑似并发执行"
fi

test_result
