# inbox-exec 测试套件

在**你自己的机器**上、对你自己的 inbox-exec 安装跑的黑盒测试：
只通过文件夹接口打交道（往 `inbox/` 投脚本、读 `executor.log` /
`out/` / `done/`），不碰执行器内部，因此实现细节改了也能继续用。

## 跑法

```bash
bash run_all.sh                 # 全部用例（t03 慢测试约 10 分钟）
SKIP_SLOW=1 bash run_all.sh     # 跳过慢测试，日常回归用这个
```

被测目录默认 `~/muse-exec`，可用 `INBOX_EXEC_HOME` 覆盖。
也可以单独跑某一个用例：`bash t01_basic_execution.sh`。

## 用例一览

| 用例 | 验什么 |
|---|---|
| t01 | 正常脚本执行、stdout/stderr 回读、原文移入 done 留档 |
| t02 | 非零退出码（exit 3）被如实记录，且不堵队列 |
| t03 | 超时脚本被 timeout-kill，杀后队列恢复（慢测试，可 SKIP_SLOW=1 跳过） |
| t04 | 执行中追加投递严格排队：start A → done A → start B → done B |
| t05 | 大输出（默认 20000 行）流式落盘不丢块 |
| t06 | 非 .sh 文件、隐藏文件被忽略；空 .sh 不堵队列、无非零记录 |

每个用例逐条打印 PASS/FAIL 并给出小结，`run_all.sh` 最后汇总；
任一失败时总入口退出码为 1。

## 注意事项

- 用例必须串行跑（共用一个执行器队列），`run_all.sh` 已按此设计。
- 投递的测试脚本名都带 `zz-inboxexec-test-` 前缀与本轮唯一标识，
  不会与你自己的脚本重名；执行后的留档按执行器的审计设计保留在
  `done/` 与 `out/` 里，可自行清理。
- 若 t03 失败且提示脚本可能残留，说明被测实现的超时杀不死
  「等子进程的脚本」（见项目 REVIEW.md 故障①），请人工检查那个
  sleep 进程。
- 等待时限等参数可用环境变量调整，见 `lib.sh` 头部注释。
