# lib.sh — inbox-exec 测试套件的公共库，由每个 t*.sh 在开头 source。
#
# 测试只通过「文件夹接口」与执行器打交道（往 inbox 投脚本、读 executor.log /
# out / done），不依赖执行器内部实现，因此适用于任何符合该接口约定的安装。
#
# 可调环境变量：
#   INBOX_EXEC_HOME   执行器根目录（默认 ~/muse-exec）
#   TEST_WAIT_NORMAL  普通脚本完成等待上限秒数（默认 60）
#   TEST_WAIT_LONG    慢测试等待上限秒数（默认 120）
#   TEST_SETTLE       「应被忽略」类断言的观察窗口秒数（默认 8）
#   TEST_TIMEOUT_WAIT t03 等 timeout-kill 出现的上限秒数（默认 660，
#                     应略大于被测安装的超时设置；参考实现为 600 秒）
#   SKIP_SLOW=1       跳过 t03 这类慢测试
#   TEST_BIG_LINES    t05 的输出行数（默认 20000）
#
# 退出码约定（每个测试脚本）：0=通过，1=失败，3=跳过。

INBOX_EXEC_HOME="${INBOX_EXEC_HOME:-$HOME/muse-exec}"
INBOX_DIR="$INBOX_EXEC_HOME/inbox"
DONE_DIR="$INBOX_EXEC_HOME/done"
OUT_DIR="$INBOX_EXEC_HOME/out"
EXEC_LOG="$INBOX_EXEC_HOME/executor.log"

TEST_WAIT_NORMAL="${TEST_WAIT_NORMAL:-60}"
TEST_WAIT_LONG="${TEST_WAIT_LONG:-120}"
TEST_SETTLE="${TEST_SETTLE:-8}"

# 本轮测试的唯一标识：所有投递脚本名都带它，避免与用户自己的脚本重名，
# 也便于事后在 done/ 与 out/ 里辨认测试留档。
RUN_ID="${TEST_RUN_ID:-$(date +%Y%m%d%H%M%S)-$$}"
TEST_TMP="${TMPDIR:-/tmp}/inbox-exec-tests-$RUN_ID"
mkdir -p "$TEST_TMP"

_t_pass=0
_t_fail=0

pass() { _t_pass=$((_t_pass + 1)); echo "  PASS: $1"; }
fail() { _t_fail=$((_t_fail + 1)); echo "  FAIL: $1"; }

# 每个测试结尾调用：打印小结并以约定退出码结束。
test_result() {
  if [ "$_t_fail" -gt 0 ]; then
    echo "RESULT: FAIL ($_t_fail failed, $_t_pass passed)"
    exit 1
  fi
  echo "RESULT: PASS ($_t_pass assertions)"
  exit 0
}

# make_name <用例代号> → 不带扩展名的唯一脚本名
make_name() { echo "zz-inboxexec-test-$RUN_ID-$1"; }

# drop_script <文件名.sh> <脚本全文>
# 先写到临时文件再 mv 进 inbox，模拟真实投递（整文件落盘），
# 避免测试自身和执行器的「写完判定」赛跑。
drop_script() {
  local name="$1" content="$2"
  printf '%s\n' "$content" > "$TEST_TMP/$name.tmp"
  mv "$TEST_TMP/$name.tmp" "$INBOX_DIR/$name"
}

# drop_file <文件名> <内容>：投递任意文件（非 .sh / 隐藏文件用例用）。
drop_file() {
  local name="$1" content="$2"
  printf '%s\n' "$content" > "$TEST_TMP/$name.tmp"
  mv "$TEST_TMP/$name.tmp" "$INBOX_DIR/$name"
}

# wait_until <上限秒数> <命令...>
# 每秒重试一次命令，成功返回 0，超时返回 1。
wait_until() {
  local deadline="$1"; shift
  local waited=0
  while [ "$waited" -lt "$deadline" ]; do
    if "$@" >/dev/null 2>&1; then return 0; fi
    sleep 1
    waited=$((waited + 1))
  done
  "$@" >/dev/null 2>&1
}

# --- 常用判定谓词（供 wait_until 调用）---

# executor.log 中出现「done <脚本名> exit=<码>」
exec_done_is() { grep -Fq "done $1 exit=$2" "$EXEC_LOG"; }

# executor.log 中出现「start <脚本名>」
exec_started() { grep -Fq "start $1" "$EXEC_LOG"; }

# executor.log 中出现「timeout-kill <脚本名>」
exec_timeout_killed() { grep -Fq "timeout-kill $1" "$EXEC_LOG"; }

# 文件存在
file_exists() { [ -f "$1" ]; }

# 文件内容包含固定串：file_contains <文件> <串>
file_contains() { grep -Fq "$2" "$1"; }

# executor.log 中某固定串第一次出现的行号（没有则输出空）
log_line_no() { grep -n -F "$1" "$EXEC_LOG" 2>/dev/null | head -n 1 | cut -d: -f1; }
