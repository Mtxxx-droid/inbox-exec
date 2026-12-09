#!/usr/bin/env bash
# run_all.sh — inbox-exec 测试套件总入口
#
# 用法：
#   bash run_all.sh                # 依次跑全部用例（t03 为慢测试，约 10 分钟）
#   SKIP_SLOW=1 bash run_all.sh    # 跳过慢测试
#   INBOX_EXEC_HOME=/path/to/dir bash run_all.sh   # 指向非默认安装目录
#
# 说明：
#   - 用例必须**串行**跑：它们共用同一个执行器队列，并行会互相干扰
#     （t04 的顺序断言尤其敏感）。
#   - 每个用例投递的脚本名都带 zz-inboxexec-test- 前缀和本轮唯一标识，
#     不会与用户自己的脚本重名；执行后的留档（done/、out/）按执行器
#     的审计设计保留，不自动删除。
#   - 退出码：全部通过（或跳过）为 0，有任一失败为 1，前置检查不过为 2。
set -u
cd "$(dirname "$0")"

HOME_DIR="${INBOX_EXEC_HOME:-$HOME/muse-exec}"
if [ ! -d "$HOME_DIR/inbox" ] || [ ! -f "$HOME_DIR/executor.log" ]; then
  echo "前置检查失败：$HOME_DIR 下找不到 inbox/ 或 executor.log。"
  echo "请先按项目 README 安装并启动执行器，或用 INBOX_EXEC_HOME 指定目录。"
  exit 2
fi

export TEST_RUN_ID="${TEST_RUN_ID:-$(date +%Y%m%d%H%M%S)-$$}"
echo "inbox-exec 测试套件"
echo "  被测目录：$HOME_DIR"
echo "  本轮标识：$TEST_RUN_ID"
echo

n_pass=0; n_fail=0; n_skip=0; failed_list=""
for t in t[0-9]*.sh; do
  [ -f "$t" ] || continue
  echo "== $t"
  bash "$t"
  rc=$?
  case "$rc" in
    0) n_pass=$((n_pass + 1)) ;;
    3) n_skip=$((n_skip + 1)); echo "RESULT: SKIP" ;;
    *) n_fail=$((n_fail + 1)); failed_list="$failed_list $t" ;;
  esac
  echo
done

echo "================ 汇总 ================"
echo "通过 $n_pass · 失败 $n_fail · 跳过 $n_skip"
if [ "$n_fail" -gt 0 ]; then
  echo "失败用例：$failed_list"
  exit 1
fi
echo "全部通过。"
exit 0
