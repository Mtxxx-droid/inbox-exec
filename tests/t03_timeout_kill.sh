#!/usr/bin/env bash
# t03 — 超时脚本被杀且队列恢复（慢测试）
#
# 投一个 sleep 3600 的脚本，断言：
#   1. 在超时上限（参考实现 600 秒）过后，executor.log 出现 timeout-kill；
#   2. 被杀后队列恢复：紧接着投的标记脚本能正常完成。
#
# 注意：
#   - 本测试默认要等约 10 分钟。赶时间可 SKIP_SLOW=1 跳过；
#     若被测安装改过超时时长，用 TEST_TIMEOUT_WAIT 指定等待上限。
#   - 若被测实现的超时杀不死「等子进程的 bash」，本测试会失败，
#     且那个 sleep 进程可能残留，请人工检查处理——这正是本测试
#     要暴露的故障模式（见 REVIEW.md 故障①）。
set -u
. "$(dirname "$0")/lib.sh"

if [ "${SKIP_SLOW:-0}" = "1" ]; then
  echo "  SKIP: SKIP_SLOW=1，跳过超时测试"
  exit 3
fi

NAME="$(make_name t03).sh"
WAIT="${TEST_TIMEOUT_WAIT:-660}"

drop_script "$NAME" "#!/bin/bash
sleep 3600"

echo "  ... 已投递 $NAME，等待 timeout-kill（上限 $WAIT 秒，参考超时 600 秒）"
if wait_until "$WAIT" exec_timeout_killed "$NAME"; then
  pass "executor.log 出现 timeout-kill $NAME"
else
  fail "$WAIT 秒内未见 timeout-kill $NAME（超时机制未生效或杀不死）"
  echo "  警告：该脚本可能仍在运行并堵住队列，请人工检查。"
  test_result
fi

MARKER="$(make_name t03marker).sh"
drop_script "$MARKER" "#!/bin/bash
echo queue-recovered-after-timeout"
if wait_until "$TEST_WAIT_NORMAL" exec_done_is "$MARKER" 0; then
  pass "超时杀掉后队列恢复，后续脚本正常完成"
else
  fail "超时后后续脚本未完成（队列未恢复，疑似 execBusy 未复位）"
fi

test_result
