#!/usr/bin/env bash
# t02 — 非零退出码被如实记录
#
# 投一个以 exit 3 结束的脚本，断言：
#   1. executor.log 记到 done 且 exit=3（不是 0、不是丢失）；
#   2. out 日志尾部有「=== exit 3」结束横幅；
#   3. 非零退出不堵队列：紧接着投的标记脚本仍能正常完成。
set -u
. "$(dirname "$0")/lib.sh"

NAME="$(make_name t02).sh"
BASE="${NAME%.sh}"

drop_script "$NAME" "#!/bin/bash
echo t02-output-before-exit
exit 3"

if wait_until "$TEST_WAIT_NORMAL" exec_done_is "$NAME" 3; then
  pass "executor.log 记录 done $NAME exit=3"
else
  fail "等待 $TEST_WAIT_NORMAL 秒未见 done $NAME exit=3"
fi

if [ -f "$OUT_DIR/$BASE.log" ] && grep -Fq "=== exit 3" "$OUT_DIR/$BASE.log"; then
  pass "out/$BASE.log 含「=== exit 3」结束横幅"
else
  fail "out/$BASE.log 缺失或不含「=== exit 3」横幅"
fi

MARKER="$(make_name t02marker).sh"
drop_script "$MARKER" "#!/bin/bash
echo queue-alive-after-nonzero"
if wait_until "$TEST_WAIT_NORMAL" exec_done_is "$MARKER" 0; then
  pass "非零退出后队列仍可执行后续脚本"
else
  fail "非零退出后后续脚本未完成（队列疑似被堵）"
fi

test_result
