# 脚本值班员（inbox-exec）

**一句话定位：给你的 AI 助手一个终端——不用 SSH，不用借 IDE。**

`inbox-exec` 是一个跑在 macOS 上的「文件夹信箱」执行器：把一个 `.sh` 脚本投进 `~/inbox-exec/inbox/`，它就自动执行；几秒后，去 `~/inbox-exec/out/` 读回结果。仅此而已——没有服务器、没有监听端口、没有网络协议。

> English version below the Chinese text.

---

## 这是什么

`inbox-exec` 由一小段 Hammerspoon（Lua）配置驱动。Hammerspoon 盯着一个文件夹：

- 新的 `.sh` 文件出现在 `inbox/` 里 → 等它写完 → 用 `/bin/bash` 执行；
- 标准输出和错误输出实时写进 `out/` 里同名的 `.log` 文件；
- 执行完，脚本本身移进 `done/` 归档，全过程记进 `executor.log`。

它执行的是**你自己的机器、你自己的登录会话、你自己的权限**下的命令——就像你亲手在终端里敲，只是敲的人换成了投递文件的那个程序或 AI 助手。

## 使用场景（这个项目为什么存在）

现在很多 AI 助手（Muse 等）已经能读写你电脑上的文件、能操作应用界面，却**没有一条干净的命令执行通道**。文件通道和命令通道之间，隔着一道很别扭的缝：

**土办法一：借 IDE 的集成终端。** 让助手去 Kiro、Antigravity、Cursor 这类 IDE 里开终端敲命令。问题一堆：

- 得一直开着一个沉重的 IDE，只为借它一个终端；
- 合成输入靠焦点，焦点被别的窗口抢走，命令就会落进错误的窗口；
- 输入是串行的、容易吞字、串行，长命令和多行脚本尤其难受；
- IDE 窗口一关、会话一断，通道就没了；
- 你亲眼看着「自己的编辑器在自己动」，观感和信任都很差。

**土办法二：上 SSH / Tailscale。** 给助手开一条正经远程通道。能用是能用，但代价是：装服务、配钥匙、维护网络可达性、操心暴露面——为了在一台**就摆在你面前、你已经登录着**的机器上跑几条命令，这套东西太重了。

**`inbox-exec` 的答案：** 助手本来就能写文件，那就让它**把命令写成文件**。

1. 助手把要跑的命令写成一个 `.sh` 脚本，投进 `inbox/`；
2. 本机执行器自动把它跑掉，结果写进 `out/`；
3. 助手读回 `out/` 里的日志，继续干活。

人不用守着，IDE 不用开着，钥匙不用配。通道的全部复杂度，就是一个文件夹。

## 工作原理

### 目录结构

```text
~/inbox-exec/
├── inbox/          # 投递口：把 .sh 脚本放这里（隐藏文件与非 .sh 不理）
│   └── hello.sh
├── out/            # 结果：每个脚本一份同名日志（hello.sh → hello.log）
│   └── hello.log
├── done/           # 归档：执行过的脚本原件都在这里，可审计
│   └── hello.sh
├── claims/         # 认领标记：脚本开跑先落标记，启动对账防重跑
├── heartbeat.txt   # 心跳：每 30 秒更新（时间戳 / busy / current 三字段）
└── executor.log    # 执行器账本：启动 / 开始 / 完成 / 超时，全程记账
```

### 执行时序

```text
投递方                inbox/              执行器                 out/           done/
  │  写 hello.sh        │                     │                     │              │
  │ ───────────────────▶│                     │                     │              │
  │                     │  目录变化通知        │                     │              │
  │                     │ ───────────────────▶│                     │              │
  │                     │        两次扫描大小不变 = 写完了            │              │
  │                     │                     │── /bin/bash 执行 ──▶│ 实时写日志    │
  │                     │                     │   完成，exit 码附在日志尾            │
  │                     │                     │── 移脚本原件 ──────────────────────▶│
  │  读 hello.log       │                     │                     │              │
  │ ◀─────────────────────────────────────────│                     │              │
```

关键机制，如实说明：

- **触发**：目录监视（path watcher）感知到 `inbox/` 变化后触发一次扫描；另有一个每 2 秒的定时扫描兜底，监视漏了也不会丢件。
- **写完检测**：扫描时先记下文件大小；**下一次扫描发现大小没变**，才认定文件已经写完、可以执行。避免读到写了一半的脚本。
- **串行执行**：一次只跑一个脚本。正在忙时，新投的脚本在 `inbox/` 里排队，不并发、不抢资源。
- **超时**：单个脚本最长跑 **10 分钟（600 秒）**，到点强制终止，并在日志里记一笔 `timeout-kill`。超时定时器**绑定具体任务实例**：到点先核对身份才动手，不会误杀已经接棒的下一个任务；终止走**进程树两级击杀**（先 SIGTERM、宽限后升级 SIGKILL），另有 **630 秒看门狗**——任务占用超过硬上限就强制复位队列，挂死的子进程堵不住队，队列可自恢复。
- **认领与启动对账**：脚本开跑前先在 `claims/` 落认领标记；执行器重载/重启时对账，未收尾的脚本记 `orphaned` 并移入 `done/`，不直接重跑——重载不丢账、非幂等脚本不被重复执行。
- **心跳与判活**：执行器每 30 秒写一次 `heartbeat.txt`（时间戳、`busy` 是否在跑、`current` 当前脚本名；行式可能是单行或 `key=value` 多行，字段口径一致）。投递前先判活：心跳时间戳在 **60 秒内**更新过才算活着；新鲜且 `busy=false` 是空闲可投；新鲜且 `busy=true` 看 `current=` 是谁在跑、跑了多久；心跳过期说明执行器停摆：先查宿主进程是否还在——至少两个独立探针交叉（如进程列表＋心跳/消费实况），单一探针查不到先怀疑探针本身；确认不在则从外部重开宿主，在则重载配置，恢复前不要盲投堆积——已写进 `inbox/` 的脚本只是在磁盘上排队，宿主回来后会被消费，须先对账、防过期任务被补跑。**投递成功 ≠ 已执行**：完成与否以 `out/` 日志的新鲜时间戳 + `executor.log` 的 `start`/`done` 行为准（注意 `out` 日志的 exit 标记后可能还有迟到的缓冲输出，别假设 exit 行是最后一行）。
- **探针/诊断脚本限界**：串行队列里一支卡住的只读探针和一支卡住的写任务代价相同。禁止无界 `find` 全家目录、全盘扫描类命令进队列；诊断脚本自带超时、只查已知路径、输出先落文件。
- **执行方式**：用 `/bin/bash <脚本路径>` 直接执行，不经过任何网络与远程协议。
- **日志格式**：`executor.log` 每行一条，前缀为本地时间：

```text
YYYY-MM-DD HH:MM:SS executor started
YYYY-MM-DD HH:MM:SS start hello.sh
YYYY-MM-DD HH:MM:SS done hello.sh exit=0
YYYY-MM-DD HH:MM:SS timeout-kill stuck.sh
```

`out/<名字>.log` 的头尾各有一行标记，中间是脚本的全部 stdout + stderr：

```text
=== hello.sh started YYYY-MM-DD HH:MM:SS ===
<脚本输出>
=== exit 0 at YYYY-MM-DD HH:MM:SS ===
```

## 快速安装

前置条件：一台 macOS、一个已登录的日常用户账户。安装全程不需要管理员密码（除非你的系统策略另有要求）。

```bash
git clone https://github.com/Mtxxx-droid/inbox-exec.git
cd inbox-exec
./install.sh
```

`install.sh` 会一步步做这些事，每一步都会打印出来，不会静默改你的系统：

1. **检查环境**：确认是 macOS，确认家目录可写。
2. **安装 Hammerspoon**（唯一的外部依赖）：本机已有就跳过；有 Homebrew 就用 `brew install --cask hammerspoon`；都没有，就从 Hammerspoon 官方发布页下载 `.app` 装进 `/Applications`。
3. **建目录**：创建 `~/inbox-exec/` 及 `inbox/`、`out/`、`done/` 三个子目录。
4. **装执行器配置**：把执行器代码以「带起止标记的托管段」形式写入 `~/.hammerspoon/init.lua`——**改之前先备份原文件**；你原有的 Hammerspoon 配置原样保留，托管段之外一个字不动。重复运行安装脚本只会更新托管段，不会叠两份。
5. **启动**：把 Hammerspoon 设为登录项并启动它，让新配置生效；若 macOS 弹出首次打开确认之类的系统框，按系统提示确认即可。
6. **授权与自检提示**：安装脚本会打开「辅助功能」设置页——**给 Hammerspoon 的辅助功能授权必须由你本人在系统设置里点开**，这是 macOS 的规定，任何软件都替不了。最后脚本会打印用法说明；照下方「怎么用」的例子投一个测试脚本、读回结果，通了就是装好了。

### 卸载

```bash
./uninstall.sh
```

卸载会移除 `init.lua` 里的托管段、`~/.hammerspoon/inbox-exec.lua` 模块文件、Hammerspoon 的登录项与 `~/inbox-exec/` 运行目录。**注意**：`done/` 里的脚本归档和 `out/` 里的日志也会随之删除——想留审计记录的话，先把整个 `~/inbox-exec/` 拷走再卸载。Hammerspoon 本体不归本项目卸载管（别的工具可能也在用它），如需删除请自行处理。

## 怎么用

投一个脚本：

```bash
cat > ~/inbox-exec/inbox/hello.sh <<'EOF'
#!/bin/bash
echo "hello from inbox-exec"
date
hostname
EOF
```

等几秒（写完检测 + 扫描间隔），读回结果：

```bash
cat ~/inbox-exec/out/hello.log
```

你会看到类似：

```text
=== hello.sh started 2026-01-01 12:00:00 ===
hello from inbox-exec
Thu Jan  1 12:00:00 ... 2026
<your-mac-name>
=== exit 0 at 2026-01-01 12:00:00 ===
```

用完确认三件事：

- `~/inbox-exec/done/hello.sh` —— 脚本原件已归档；
- `~/inbox-exec/executor.log` —— 有对应的 `start` / `done ... exit=0` 两行；
- `inbox/` 已空 —— 没有积压。

**小提示**：同名脚本重复投递会覆盖同名 `.log`。想保留每一份结果，给脚本起带时间戳的唯一名字，例如 `check-20260101-120000.sh`。

## 与其他方案对比

| 维度 | 借 IDE 集成终端 | SSH | Tailscale + SSH | **inbox-exec** |
|---|---|---|---|---|
| 依赖 | 一个装好的 IDE | sshd + 钥匙 | Tailscale 账号/客户端 + sshd + 钥匙 | Hammerspoon |
| 重量 | 重：IDE 常驻 | 中：常驻服务 + 配置 | 重：网络层 + 服务 + 配置 | **轻：一段 Lua 配置** |
| 稳定性 | 差：靠焦点与合成输入，窗口关了就断 | 好 | 好（网络通时） | **好：文件落盘即算数，与窗口无关** |
| 暴露面 | IDE 本身 | 网络端口 | 尾网内的服务 | **无监听端口；但 inbox 目录即执行权（见 SECURITY.md）** |
| 审计 | 差：敲过什么全靠回忆 | 中：靠 shell 历史 | 中 | **好：脚本原件 + 输出 + 账本全量留档** |
| 适用 | 临时救急 | 远程机器、正经运维 | 跨网络的自有设备 | **本机、已登录、助手已有文件通道** |

## 开发故事

这个项目是在一个晚上被现实逼出来的，过程如实记录：

1. 起初走的是「借终端」路线：让 AI 助手借用 Kiro 的集成终端跑命令。屡屡出事——焦点被别的窗口抢走、命令落错地方、输入串扰。助手明明有文件通道，却要隔着一个 IDE 的窗口「敲键盘」，这条路本身就不对。
2. 接着试了 Tailscale + SSH 的正经方案：装好了客户端，却卡在官方服务维护期的只读状态，设备批准过不了——远水救不了近火。
3. 于是换思路：既然助手能写文件，那就**用文件当通道**。当晚用 Hammerspoon 的文件夹监视 + 定时扫描拼出第一版，端到端实测：一支测试脚本投进去，**约 6 秒**后结果就躺在 `out/` 里了。没有窗口、没有焦点、没有钥匙。
4. 当晚还交了一笔学费：曾试图用 Hammerspoon 的命令行工具（`hs` CLI）给它送指令，结果一个 CLI 进程挂死、把执行队列堵了好几分钟。自此定下规矩——**给 Hammerspoon 送东西走它的配置与控制台，不走 CLI**；本项目本身则只靠「文件投递 + 定时扫描」，不依赖任何额外的指令通道。

## 经验泛化：这套办法还能用在哪

本项目不只是一个执行器，更是一个可迁移的模式。把经验抽成四段，换个场景照样成立：

### 1. 原理

- **用文件夹信箱解耦命令通道**：投递方与执行方从不直接对话，只共享一个目录契约——`inbox/` 投递、`out/` 回执、`done/` 归档、账本记全程。两边各自独立，任何一边重启、换实现，契约不变。
- **复用已有通道，不新开通道**：谁本来就能写文件，谁就能派活。不需要新开端口、新配钥匙、新维护一条网络可达性——通道的复杂度等于一个文件夹。
- **落盘即契约**：任务原件、输出、退出码都落盘，可审计、可重放、失败可定位；不靠窗口焦点和合成输入这类易碎的隐式状态。
- **把不确定性关进机制里**：写完检测（大小两次不变才执行）、串行排队、超时强杀——分别对付「读到半截文件」「并发抢资源」「一个任务挂死堵全队」。
- **通道健康与任务健康是两件事**：必须有独立于任务的心跳信号，区分「执行器死了」和「某个 job 卡住了」——没有心跳时两种故障长得一模一样，处置却完全相反（重载配置 vs 等超时/杀 job）。诊断动作本身也是任务，同样受串行与超时约束：探针限界（已知路径、自带超时、禁无界扫描）与主任务同规矩。心跳只证明执行器活着，不证明 job 在推进（`busy=true` 且 `current` 不变超过超时阈值仍要靠超时强杀）；心跳文件被同步盘/共享目录放大时时间戳不可信；机器睡眠时心跳过期是正常态，不能据此判故障重启。判活阈值取心跳间隔的 2 倍（本项目 30 秒心跳 → 60 秒判活）。
- **离线暂存与上线对账**：信箱在目标机本机时，机器离线（睡眠/关机/未登录）意味着投递方连信箱都够不着——不是「任务在 inbox 里排队」，而是「任务根本没投进去」。处置分三步：①投递方把脚本暂存在自己一侧，唯一命名带日期；②机器上线后先对账再投递——查 `out/` 是否已有同名回执、远端/目标状态是否已被别的路径推进，避免积压与新任务重复执行；③积压按原顺序消化，过期任务（如只对当晚有效的检查）显式作废而不是补跑。场景族：一切「执行端在本机、投递端在别处」的通道（本执行器、本地 agent、桌面自动化）遇夜间离线；路径变体：信箱放同步盘可离线投递，但等于把执行权扩给所有能写该目录的人，须按 SECURITY.md 权衡；或执行端常开（服务器/NAS）从源头消除离线窗。失效边界：暂存脚本的假设（路径、版本、目标状态）随离线时长衰减，上线对账时须先验证假设仍成立，验证不了就只做只读检查、不直接执行写操作。
- **宿主进程整体退出、看门狗同死**：进程内自愈（超时强杀、看门狗、配置重载）救不了宿主进程本身的退出——宿主不在时，监听、心跳与看门狗一起消失，共用同一宿主的多个监听器还会同死（相关性故障）。判活因此分三层、不可互相替代：机器在线 ≠ 文件通道可写 ≠ 执行器活着；前两层都正常时脚本仍可写进 `inbox/` 在磁盘上排队，但不会被消费。处置：以心跳时间戳过期为判据，从宿主之外重开宿主进程（另一条通道、系统服务管理器或人工），心跳恢复新鲜后再对账消化积压，过期任务显式作废。场景族：一切寄生在 GUI 宿主/常驻进程里的监听器（本执行器、快捷键与自动化监听、菜单栏工具）遇宿主崩溃、被退出或更新重启；路径变体：把看门狗放到宿主之外（launchd/systemd 定时探活＋拉起、外部监控查心跳文件时间戳），或把执行器迁到系统服务管理器托管的独立进程，从源头脱离 GUI 宿主生命周期。失效边界：外部拉起须防重复实例与登录会话未就绪（未登录时 GUI 宿主起不来，拉起只会反复失败）；机器睡眠时心跳过期是正常态，外部看门狗须区分睡眠与宿主退出，否则会误拉起、误报。
- **判活探针本身会假阴性**：判活结论的质量上限是探针的质量——按名字匹配的进程探针（如 `pgrep -ifl <name>`）会因进程名/参数形态、权限可见性、匹配口径而查不到实际在运行的宿主；「探针查不到」只证明探针没看见，不证明进程死了。判活因此至少两个互相独立的探针交叉：进程列表（`ps`/`lsappinfo` 一类）、心跳时间戳新鲜度、inbox 实际被消费的回执，三者任一为活证据即不得判死；探针互相矛盾时先怀疑探针、换探针复测，不要直接重开宿主——对活着的宿主误重开会制造重复实例、打断正在跑的任务，把假故障变成真故障。场景族：一切「先判活再决定重开/重投/报警」的自动化（本执行器、常驻监听器、菜单栏工具、本地服务守护）；路径变体：以行为证据代名字匹配（心跳在更新、队列在消费即活，不必先找到进程），或用系统服务管理器查询（launchd/systemd 的服务状态）代替进程名匹配。失效边界：双探针若共用同一数据源（如都靠进程名匹配）则不算独立、会同错；心跳新鲜只证明宿主活着，不证明每个监听器都活着，单个监听器死掉仍须靠其自身回执判。
- **权限边界即观测边界**：脚本继承宿主进程（Hammerspoon）的系统权限（TCC），执行器能跑通不等于能看全。宿主未获「完全磁盘访问」时，受保护区域（`~/Library/Containers`、Group Containers、Mail/Messages、浏览器配置、废纸篓等）读不到或量不准，`du` 一类统计会静默少算——「没测到」不能当「不存在」。场景族：一切借宿主进程权限执行的通道（本执行器、IDE 终端、自动化 App、launchd 任务）做盘点/瘦身/审计时；路径变体：给宿主开完全磁盘访问（等于把该权限给所有投递脚本，须按 SECURITY.md 权衡）、改看系统「储存空间」明细、或在报告里显式标注盲区；失效边界：权限状态随系统版本与用户授权变化，旧结论不可沿用，盘点前先实测一个受保护路径可读再下结论。

### 2. 场景族

同一原理覆盖一整族问题，区别只在投递方和载荷：

| 场景 | 投递方 | 载荷例子 |
|---|---|---|
| AI 助手远程执行（本项目） | 能写文件、不能跑命令的助手 | `.sh` 脚本 |
| 文件到达触发自动化 | 导出/下载/同步工具 | 待转码的视频、待导入的数据文件 |
| 跨工具桥接 | 只会写文件的工具 A | 给只会跑命令的工具 B 的任务单 |
| 人机交接与审批队列 | 人或上游系统 | 待确认后才执行的批处理单 |
| 离线排队 | 随时投递、机器醒了再跑 | 夜间备份、报表生成 |
| 审计型批处理 | 定时或手动投递 | 每份输入一份输出、全程留档的任务 |

### 3. 路径变体

换实现时，下面每一项都可以替换，原理不变：

- **监视方式**：目录监视（path watcher）+ 定时扫描兜底（本项目）；或 launchd `WatchPaths`、systemd `.path`、inotify、纯轮询。
- **载荷格式**：可执行脚本（最灵活、风险最高）；或结构化任务单（如 JSON）+ 执行器内置白名单动作（更安全，适合投递方不可全信时）；或待处理文件本身。
- **执行策略**：串行（简单可预测）或限并发；加优先级、超时、失败重试；用唯一命名/幂等键防重复执行。
- **回执方式**：同名日志文件（本项目）；或状态文件、心跳文件、系统通知、写回数据库。
- **部署位置**：本机登录会话（本项目）；或常开的服务器、NAS、容器挂载卷——位置决定「机器睡了还能不能跑」。

### 4. 失效边界

这些情况下别用这套模式，或必须先补强：

- **需要实时交互**：流式输出、交互式终端（TTY）、中途要人确认的任务——信箱是异步的，硬套只会别扭。
- **投递目录不可信**：能写 `inbox/` 就等于能以你的身份跑任意命令。目录一旦进了网盘/共享同步，等于把执行权发给所有能写的人；此时必须改用白名单任务单、签名校验或最小权限账户。
- **执行方不在线**：机器关机、睡眠、未登录时任务只会排队等待；有硬时限的任务不能只靠它。
- **非幂等任务重复投递**：同名覆盖、重复投递会重复产生副作用；没有幂等键就不要自动重试。
- **规模超出单机单队列**：多机调度、大并发、需要负载均衡时，应该上正经的任务队列、SSH 或 CI，别用文件夹硬撑。
- **把「没投进去」当「在排队」**：目标机离线时本地信箱不可达，投递方若不暂存、不对账，上线后要么漏跑、要么与已推进的状态重复执行；离线期间的任务必须有暂存清单，上线先对账再消化。
- **把「机器在线、文件能写」当执行器活着**：宿主进程退出时机器照常在线、`inbox/` 照常可写，脚本只是躺在磁盘上排队；只看在线状态不看心跳时间戳，会把积压误判成「已投递待执行」，甚至继续盲投。判活只认心跳新鲜度，恢复靠外部重开宿主，进程内看门狗对此无能为力。
- **单一探针查不到就判死、直接重开宿主**：名字匹配探针假阴性时，宿主其实活着（心跳新鲜、队列照常消费），照探针结论重开会多出一个实例、打断在跑任务。探针与心跳/消费实况矛盾时，先换独立探针复测，确认真死再重开。
- **拿执行器读数做全盘结论**：宿主无完全磁盘访问时，受保护区域的占用读不到/少算，凭此断言「无大占用」是假阴性；先补权限、换系统明细，或把盲区写进结论。

## 已知限制

- **电脑必须开着、且你已登录**。Hammerspoon 跑在你的登录会话里；合盖睡眠、注销、关机时，脚本只会躺在 `inbox/` 里等，不会自己醒来执行。
- **只认 `.sh`**。`inbox/` 里的其他文件（包括隐藏文件）会被忽略，不会报错，也不会执行。
- **串行执行**。一次一个脚本；一个脚本挂住，后面的全部排队——唯一的兜底是 10 分钟超时强杀。投长任务前请想清楚它会不会堵住后面的活。
- **等待输入的脚本会堵死单队列（2026-12-23 实测）**：原理——串行队列前没有人坐在终端前，任何读标准输入的命令（交互式 CLI、确认提示、分页器）都会一直等下去，直到 10 分钟超时强杀，后面排队的活全部陪等；场景族——一切无人值守单队列执行器（文件夹信箱、定时脚本、CI 步骤）里调用可能交互的命令行工具；路径变体——投递脚本里给这类命令显式关输入（`cmd </dev/null`）、加非交互参数（如 `--yes` / `--non-interactive`，以工具自身文档为准），并给单个命令设比队列超时更短的时限，让它自己先失败退出、把队列还回来；失效边界——关输入只治「等输入」，治不了死循环、等锁、等网络，这几类仍靠超时强杀与日志定位；确需输入的任务不适合进无人值守队列，应改成参数或文件传入。
- **不要在脚本里回调宿主自身的命令行（2026-12-23 实测）**：原理——脚本是宿主（Hammerspoon）自己拉起来的，脚本里再调用宿主的命令行/IPC（如 `hs`）等于让宿主等脚本退出、脚本等宿主响应，构成自等待，串行队列被一条脚本堵住，后面的活全部进不来，心跳却可能仍新鲜（`busy=true`、`current=` 指向堵住的那条）；场景族——一切「宿主拉起任务、任务又回调宿主」的单队列执行器（文件夹信箱、编辑器插件任务、自动化宿主的脚本步）；路径变体——需要宿主能力时在宿主配置侧（Lua）直接做，或用文件信号让宿主侧处理，不要从队列脚本里回调；确须调用外部工具时仍按上一条关输入、设短于队列超时的单命令时限；恢复时先看心跳 `busy/current` 定位堵住的脚本，杀宿主进程可能连心跳一起停、未必立刻恢复队列，恢复判据是心跳新鲜且 `busy=false` 后一条探针脚本能跑通回读；失效边界——从外部终端调用宿主命令行不在此列（调用者不是队列里的任务）；不是每一次回调必堵，但堵一次的代价是整条队列陪等，不值得赌。
- **投递脚本的编码要显式声明（2026-12-24 实测）**：原理——投进 `inbox/` 的脚本是跨机器、跨 locale 搬运的源码，内嵌解释器代码（heredoc 里的 Python 等）只要含非 ASCII 字符而没声明编码，解释器就可能在解析阶段直接拒绝（Non-UTF-8 类报错），整条脚本零改动退出——这次运气好是解析期失败、没写坏任何东西，若是运行期才乱码，写进文件的就是坏数据；场景族——一切「生成脚本投递到另一台机器执行」的通道（文件夹信箱、远程批量脚本、配置下发）里内嵌的解释器代码与非 ASCII 文案；路径变体——编码声明写在内嵌代码最前面（如 Python 的 `# -*- coding: utf-8 -*-`），文件读写显式指定 `encoding="utf-8"`、不靠 locale 猜；或者反过来把投递载荷保持纯 ASCII（文案走单独文件/base64），从源头避开编码问题；跑完仍按老规矩回读标记行数，确认文案真的落盘而不是乱码落盘；失效边界——声明编码只解决「按什么编码读」，解决不了传输途中字节已被改坏（转码、截断），那类问题靠投递前后哈希/标记回读发现；解析期失败零改动是好事，但不能指望每次都失败得这么干净。
- **操作窗口先回读几何、截屏优先截区域（2026-12-30 实测）**：原理——投递脚本做截屏/合成点击时，用的坐标是先前采样到的窗口位置；采样与动作之间窗口可能被移动或缩放，坐标随之失效，点击落点无从定论，全屏截屏也可能整张失败而按窗口区域截却成功；场景族——一切无人值守脚本对某个窗口做截屏或合成输入（镜像窗口、应用窗口、虚拟机控制台）；路径变体——动作前紧贴着再回读一次窗口几何，与采样值不符就中止、不硬点；截屏优先按窗口矩形截区域而非整屏；动作后再截一次或回读状态，前后对照确认真的生效；失效边界——几何静止不等于焦点在该窗口、权限足够或平台允许合成输入，受保护窗口可能截出黑屏、合成输入可能被拒；回读只是把竞态窗口压到最小，窗口持续移动时应等它静止，或改走无障碍/API 通道。
- **执行器 PATH 是最小集，查不到工具不等于没装（2026-12-30 实测）**：原理——投递脚本不是从登录 shell 启动的，继承的是宿主进程的最小 PATH（本机实测只有 `/usr/bin:/bin:/usr/sbin:/sbin`），不含 `~/bin`、`/opt/homebrew/bin` 等用户目录；于是 `command -v <工具>` 查不到、脚本报「未安装」，而工具其实好好装在非 PATH 目录里、甚至已登录可用——把「不在 PATH」误判成「不存在」，会白白宣布阻塞、去请人登录或重装；场景族——一切由 GUI 宿主、定时器、服务管理器拉起的无人值守脚本（文件夹信箱、cron、launchd、CI）里调用用户自装的命令行工具；路径变体——脚本开头显式补 PATH（如 `export PATH="$HOME/bin:/opt/homebrew/bin:$PATH"`，按本机实际安装位置写），或直接用工具的绝对路径并先 `[ -x "$HOME/bin/gh" ]` 验存在再调用；宣布「工具没装/通道阻塞」前先盘点常见非 PATH 目录（`~/bin`、`/usr/local/bin`、包管理器前缀、应用自带 CLI）与已登录身份，再下结论；失效边界——补 PATH 只解决「找得到」，解决不了工具未登录、权限不足、版本不对；把用户目录加进 PATH 也扩大了同名程序被优先执行的面，只加自己可信的目录，关键工具仍以绝对路径或版本回读确认身份。
- **结果靠轮询读回**。没有推送通知；投递方先看 `heartbeat.txt` 判活，再去 `out/` 看日志（或看 `executor.log` 的 `done` 行）确认完成。
- **同名覆盖**。同名脚本的 `out` 日志会被新一次执行覆盖，见「怎么用」里的唯一命名提示。
- **仅 macOS**。依赖 Hammerspoon，没有 Windows / Linux 版本。
- **权限继承 Hammerspoon**。脚本以 Hammerspoon 的 TCC 权限运行；未给它「完全磁盘访问」时，`~/Library/Containers`、Group Containers、Mail/Messages、浏览器配置、废纸篓等区域读不到或量不准。做全盘瘦身/占用盘点前先确认权限或改看系统「储存空间」明细，不要凭执行器读数断言这些区域无大占用。

## 安全

**先读 [SECURITY.md](SECURITY.md)，再决定装不装。** 一句话版本：谁能往 `inbox/` 写文件，谁就能在你的机器上以你的身份跑任意命令。这个工具只适用于你自己的机器，绝不要把 `inbox/` 放进任何网盘或共享同步目录。

## 免责与许可

- 本项目与 Meta、Anthropic、Hammerspoon 以及文中提到的任何 IDE / 服务均无隶属关系，是独立的个人开源工具；「Muse」等名称仅用于描述使用场景。
- 本项目按现状提供，不附带任何担保；用它在你机器上执行了什么命令，后果由你自负——好在每一支脚本和每一次输出都有全量留档可查。
- 许可证：[MIT](LICENSE)。

---

# inbox-exec (English)

**A terminal for your AI assistant — no SSH, no borrowed IDE.**

`inbox-exec` is a folder-mailbox command executor for macOS. Drop a `.sh` script into `~/inbox-exec/inbox/` and it runs automatically; seconds later, read the result from `~/inbox-exec/out/`. That's it — no server, no listening port, no network protocol.

## What it is

A small piece of Hammerspoon (Lua) configuration watches one folder:

- A new `.sh` file lands in `inbox/` → the executor waits until the file is fully written → runs it with `/bin/bash`;
- stdout and stderr stream into a same-named `.log` in `out/`;
- When finished, the script itself is archived into `done/`, and everything is recorded in `executor.log`.

Commands run **on your machine, in your login session, with your privileges** — exactly as if you typed them in a terminal yourself, except the "typing" is a file drop.

## Why it exists

Many AI assistants today can read and write files on your computer and drive app UIs, yet have **no clean way to run a command**. The usual workarounds are both awkward:

- **Borrowing an IDE's integrated terminal** (Kiro, Antigravity, Cursor, …): you keep a heavy IDE open just for its terminal; synthetic keystrokes depend on window focus and land in the wrong window when focus is stolen; input is serial and lossy; close the IDE and the channel is gone.
- **SSH / Tailscale**: works, but means running a service, managing keys, and maintaining network reachability — a lot of machinery to run a few commands on a machine that is *right in front of you and already logged in*.

`inbox-exec` uses the channel the assistant already has — files. The assistant writes the command as a script into `inbox/`; the executor runs it and writes the result to `out/`; the assistant reads it back. No babysitting, no IDE, no keys.

## How it works

```text
~/inbox-exec/
├── inbox/          # drop .sh scripts here (hidden files and non-.sh are ignored)
├── out/            # one .log per script: hello.sh → hello.log
├── done/           # archive of every executed script, for audit
├── claims/         # claim markers: written before a script runs; startup reconciliation prevents re-runs
├── heartbeat.txt   # heartbeat: refreshed every 30 s (timestamp / busy / current)
└── executor.log    # ledger: started / start / done / timeout-kill
```

- **Trigger**: a path watcher on `inbox/`, backed by a scan every 2 seconds so nothing is missed.
- **Write-completion detection**: a file's size is recorded on one scan; only when the size is unchanged on the next scan is the file considered fully written and executed.
- **Serial execution**: one script at a time; new arrivals queue in `inbox/`.
- **Timeout**: a single script may run at most **10 minutes (600 s)**, then it is terminated and a `timeout-kill` line is logged. The timeout timer is **bound to the specific job instance** — it verifies identity before acting, so it never kills the next job that already took over. Termination is a **two-stage process-tree kill** (SIGTERM, then SIGKILL after a grace period), plus a **630 s watchdog**: if a job holds the queue past the hard limit, the queue is force-reset, so a hung child process cannot block the queue — it recovers on its own.
- **Claims and startup reconciliation**: before a script runs, a claim marker is written to `claims/`. On reload/restart the executor reconciles: unfinished scripts are logged as `orphaned` and moved to `done/`, never re-run directly — no lost accounting, no duplicate execution of non-idempotent scripts.
- **Heartbeat and liveness**: every 30 s the executor writes `heartbeat.txt` (timestamp, `busy`, `current` script name; the layout may be a single line or `key=value` lines — the fields are the contract). Check liveness before submitting: a timestamp updated within **60 s** means alive; fresh + `busy=false` means idle, safe to submit; fresh + `busy=true` — look at `current=` to see what is running and for how long; a stale heartbeat means the executor is down: first check whether the host process itself is still running — cross-check with at least two independent probes (e.g. the process list plus heartbeat/consumption evidence), and when a single probe finds nothing, suspect the probe first; if the host is confirmed gone, relaunch it from outside, and if it is running, reload its config, and don't pile up submissions before it recovers — scripts already written into `inbox/` are merely queued on disk and will be consumed when the host returns, so reconcile first to keep expired jobs from running late. **Submitted ≠ executed**: completion is proven by a fresh `out/` log timestamp plus the `start`/`done` lines in `executor.log` (note: late buffered output may appear after the exit marker in an `out` log — don't assume the exit line is last).
- **Bound your probe/diagnostic scripts**: in a serial queue, a stuck read-only probe costs exactly as much as a stuck write job. No unbounded `find` over the home directory or full-disk scans in the queue; diagnostics carry their own timeout, check known paths only, and write output to a file first.
- **Execution**: `/bin/bash <script>` directly — no network, no remote protocol.
- **Logs**: `out/<name>.log` wraps the script's full stdout + stderr between `=== <name> started ... ===` and `=== exit <code> at ... ===` markers; `executor.log` keeps one timestamped line per event.

## Install

Requires macOS and a logged-in user account.

```bash
git clone https://github.com/Mtxxx-droid/inbox-exec.git
cd inbox-exec
./install.sh
```

`install.sh` prints every step it takes:

1. Sanity-checks macOS and a writable home directory.
2. Installs **Hammerspoon** (the only external dependency): skipped if present; via Homebrew if available; otherwise downloads the official `.app` into `/Applications`.
3. Creates `~/inbox-exec/` with `inbox/`, `out/`, and `done/`.
4. Installs the executor into `~/.hammerspoon/init.lua` as a clearly marked managed block — **backing up your existing file first** and leaving the rest of your Hammerspoon config untouched. Re-running the installer only updates the managed block.
5. Registers Hammerspoon as a login item and starts it so the new config takes effect. If macOS shows a first-launch confirmation, follow the system prompt.
6. Opens the Accessibility settings pane and prints usage notes: **granting Hammerspoon Accessibility access is a click only you can make** — macOS reserves it for the user, and no installer can do it for you. Then run the smoke test under Usage to verify end-to-end.

Uninstall with `./uninstall.sh`: it removes the managed block from `init.lua`, the `~/.hammerspoon/inbox-exec.lua` module, the Hammerspoon login item, and the `~/inbox-exec/` runtime directory — including the `done/` and `out/` archives, so copy them away first if you want to keep the audit trail. Hammerspoon itself is not removed (other tools may use it).

## Usage

```bash
cat > ~/inbox-exec/inbox/hello.sh <<'EOF'
#!/bin/bash
echo "hello from inbox-exec"
date
hostname
EOF

# a few seconds later:
cat ~/inbox-exec/out/hello.log
```

Tip: reusing a script name overwrites its previous `.log`. Use unique, timestamped names (e.g. `check-20260101-120000.sh`) when you need to keep every result.

## Compared with the alternatives

| | IDE terminal borrowing | SSH | Tailscale + SSH | **inbox-exec** |
|---|---|---|---|---|
| Dependencies | A full IDE | sshd + keys | Tailscale account/client + sshd + keys | Hammerspoon |
| Weight | Heavy: IDE always open | Medium: a running service | Heavy: network layer + service | **Light: one Lua config block** |
| Reliability | Fragile: focus & synthetic input; dies with the window | Good | Good (when network is up) | **Good: a file on disk is the contract** |
| Exposure | The IDE itself | A network port | Services inside your tailnet | **No listening port — but write access to `inbox/` *is* code execution (see SECURITY.md)** |
| Audit trail | Poor: memory and shell history | Partial | Partial | **Full: script, output, and ledger are all kept** |
| Best for | Emergencies | Remote machines, real ops | Your devices across networks | **Local, logged-in machine where the assistant already has file access** |

## How it came to be

Built in one evening, out of frustration:

1. The first approach borrowed Kiro's integrated terminal for an AI assistant. It kept going wrong — focus stolen by other windows, commands landing in the wrong place, garbled input. An assistant that can write files shouldn't have to "type" through an IDE window.
2. The grown-up alternative, Tailscale + SSH, was set up next — and stalled on the provider's maintenance read-only state, which blocked device approval. 
3. So the channel became the file system itself: Hammerspoon folder watching plus a polling scan. First end-to-end test: a script dropped into `inbox/` had its result sitting in `out/` **about 6 seconds** later. No windows, no focus, no keys.
4. One lesson was paid for that night: a hung `hs` CLI process once blocked the execution queue for minutes. Rule since then — talk to Hammerspoon through its config and console, not the CLI; and this project deliberately depends on nothing but file drops plus a timer.

## Generalizing the pattern

This project is one instance of a transferable pattern, in four parts:

### 1. Principle

- **Decouple the command channel with a folder mailbox**: producer and executor never talk directly; they share a directory contract — `inbox/` to submit, `out/` for receipts, `done/` for archive, a ledger for the full history. Either side can restart or be reimplemented without breaking the contract.
- **Reuse a channel you already have**: whoever can write files can submit work. No new port, no new keys, no new network reachability to maintain — the whole channel is one folder.
- **On disk = contract**: task, output, and exit code are all persisted, so everything is auditable, replayable, and debuggable — no fragile implicit state like window focus or synthetic keystrokes.
- **Contain uncertainty with mechanisms**: write-completion detection (size unchanged across two scans), serial queueing, and timeout kills handle half-written files, resource contention, and one stuck task blocking the queue.
- **Channel health and job health are different things**: you need a heartbeat signal independent of any job to tell "the executor is dead" from "one job is stuck" — without it the two failures look identical while demanding opposite responses (reload the config vs wait for the timeout / kill the job). Diagnostics are jobs too, bound by the same serial and timeout rules: bound your probes (known paths, own timeout, no unbounded scans). A heartbeat only proves the executor is alive, not that a job is progressing (`busy=true` with an unchanged `current` past the timeout still needs the timeout kill); timestamps are untrustworthy if the heartbeat file is amplified by a sync/shared folder; a stale heartbeat while the machine sleeps is normal, not a fault to restart over. Set the liveness threshold to twice the heartbeat interval (here: 30 s heartbeat → 60 s liveness).
- **Offline staging and catch-up reconciliation**: when the mailbox lives on the target machine itself, an offline machine (asleep, off, logged out) means the producer cannot even reach the mailbox — the job is not "queued in inbox/", it was never submitted. Handle it in three steps: (1) the producer stages scripts on its own side, uniquely named with the date; (2) when the machine returns, reconcile before submitting — check `out/` for an existing receipt and whether the target state was already advanced by another path, so backlog and new work do not execute twice; (3) drain the backlog in original order, and explicitly void expired jobs (e.g. checks valid only for that night) instead of running them late. Scenario family: any channel whose executor is on the local machine while the producer is elsewhere (this executor, local agents, desktop automation) hitting overnight offline windows. Path variants: putting the mailbox in a synced folder allows offline submission but extends execution rights to everyone who can write there (weigh per SECURITY.md); or keep the executor always-on (server/NAS) to remove the offline window entirely. Failure boundary: a staged script's assumptions (paths, versions, target state) decay with offline duration — re-verify them during reconciliation, and if they cannot be verified, run read-only checks only, never the write.
- **When the host process itself exits, the watchdog dies with it**: in-process self-healing (timeout kills, watchdogs, config reloads) cannot rescue the host process's own exit — with the host gone, the watcher, the heartbeat and the watchdog vanish together, and every listener sharing that host dies at once (correlated failure). Liveness is therefore three separate layers, none implying the next: machine online ≠ file channel writable ≠ executor alive; with only the first two healthy, scripts can still be written into `inbox/` and queue on disk, but nothing consumes them. Response: treat a stale heartbeat timestamp as the signal, relaunch the host from outside it (another channel, the OS service manager, or a human), and once the heartbeat is fresh again, reconcile and drain the backlog, explicitly voiding expired jobs. Scenario family: any listener living inside a GUI host or resident process (this executor, hotkey/automation listeners, menu-bar tools) when the host crashes, is quit, or restarts for an update. Path variants: move the watchdog outside the host (launchd/systemd periodic probe-and-relaunch, or an external monitor watching the heartbeat file's timestamp), or move the executor into its own service-manager-supervised process, detached from the GUI host's lifecycle. Failure boundary: external relaunch must guard against duplicate instances and a not-yet-ready login session (a GUI host cannot start before login; relaunching only fails in a loop); a stale heartbeat while the machine sleeps is normal, so an external watchdog must tell sleep apart from host exit or it will relaunch and alarm spuriously.
- **The liveness probe itself can false-negative**: a liveness verdict is only as good as the probe behind it — a name-matching process probe (e.g. `pgrep -ifl <name>`) can miss a host that is in fact running, due to process name/argv shape, visibility permissions, or matching rules; "the probe found nothing" proves the probe didn't see it, not that the process is dead. Judge liveness with at least two mutually independent probes: the process list (`ps`/`lsappinfo`-style), heartbeat timestamp freshness, and actual inbox consumption receipts — any one showing life forbids a death verdict. When probes disagree, suspect the probe and re-measure with a different one before relaunching the host: relaunching a live host creates duplicate instances and interrupts running jobs, turning a false fault into a real one. Scenario family: any automation that decides relaunch/resubmit/alarm from a liveness check (this executor, resident listeners, menu-bar tools, local service guards). Path variants: prefer behavioural evidence over name matching (a heartbeat that keeps updating, a queue that keeps draining, means alive — no need to find the process first), or ask the OS service manager (launchd/systemd service state) instead of matching process names. Failure boundary: two probes sharing one data source (both matching process names) are not independent and will err together; a fresh heartbeat proves the host is alive, not that every listener inside it is — a single dead listener still needs its own receipt to detect.
- **The permission boundary is the observation boundary**: scripts inherit the host process's (Hammerspoon's) system permissions (TCC); a channel that runs fine does not necessarily see everything. Without Full Disk Access for the host, protected areas (`~/Library/Containers`, Group Containers, Mail/Messages, browser profiles, Trash, …) are unreadable or under-measured — `du`-style totals silently undercount, and "not measured" must never be read as "not there". Scenario family: any channel executing under a host process's permissions (this executor, IDE terminals, automation apps, launchd jobs) used for inventory/cleanup/audit. Path variants: grant the host Full Disk Access (which grants it to every submitted script — weigh per SECURITY.md), consult the system's Storage breakdown instead, or state the blind spot explicitly in the report. Failure boundary: permission state changes with OS versions and user grants, so never reuse an old conclusion — probe one protected path before concluding.

### 2. Scenario family

The same principle covers a family of problems; only the producer and payload change: AI assistants that can write files but not run commands (this project); file-arrival automation (transcode/import whatever lands in a folder); bridging a file-only tool to a command-only tool; human-in-the-loop approval queues; offline queueing (submit anytime, run when the machine wakes); and audit-first batch jobs where every input, output, and exit code is kept.

### 3. Path variants

Each piece can be swapped without changing the principle: **watching** via path watcher + polling fallback (here), launchd `WatchPaths`, systemd `.path`, inotify, or pure polling; **payload** as executable scripts (most flexible, most risk), structured task files (e.g. JSON) executed against an allowlist (safer when producers aren't fully trusted), or the data file itself; **execution policy** serial or bounded-parallel, with priorities, timeouts, retries, and unique names / idempotency keys; **receipts** as log files (here), status/heartbeat files, notifications, or database writes; **placement** in a local login session (here), or on an always-on server, NAS, or container volume — which decides whether jobs run while your machine sleeps.

### 4. Failure boundaries

Don't use this pattern, or harden it first, when: the task needs **real-time interaction** (streaming, a TTY, mid-run confirmation) — a mailbox is asynchronous; the **inbox is writable by anyone untrusted** — write access *is* code execution as you, so a synced/shared inbox hands that power to everyone, and you need allowlisted tasks, signature checks, or a least-privilege account; the **executor may be offline** (asleep, logged out) and the job has a hard deadline; the task is **non-idempotent** and could be submitted twice — no idempotency key, no automatic retries; or the scale is **multi-machine / high-concurrency**, where a real job queue, SSH, or CI is the right tool.
- **Mistaking "never submitted" for "queued"**: while the target machine is offline its local mailbox is unreachable; without producer-side staging and catch-up reconciliation, jobs are either lost or executed twice against already-advanced state. Offline-period work needs a staging list, reconciled before it drains.
- **Mistaking "machine online, files writable" for a live executor**: when the host process has exited, the machine stays online and `inbox/` stays writable — scripts just sit queued on disk. Judging by online status instead of heartbeat freshness misreads the backlog as "submitted, awaiting execution" and invites more blind submissions. Liveness is heartbeat freshness only; recovery means relaunching the host from outside, which no in-process watchdog can do.
- **Declaring death from one empty probe and relaunching at once**: when a name-matching probe false-negatives, the host is actually alive (fresh heartbeat, queue draining normally), and relaunching on the probe's word spawns a duplicate instance and interrupts running jobs. When a probe contradicts heartbeat or consumption evidence, re-measure with an independent probe and relaunch only on confirmed death.
- **Drawing whole-disk conclusions from executor readings**: without Full Disk Access on the host, protected areas are unreadable or undercounted, and "no large usage there" is a false negative; fix permissions, use the system breakdown, or write the blind spot into the conclusion.

## Known limitations

- **The machine must be awake and you must be logged in.** Hammerspoon lives in your login session; scripts dropped while the Mac is asleep or logged out simply wait in `inbox/`.
- **`.sh` only.** Anything else in `inbox/` (including hidden files) is ignored.
- **Serial execution.** One stuck script blocks the queue; the only safety net is the 10-minute timeout kill.
- **A script waiting on input deadlocks the single queue (observed 2026-12-23)**: principle — nobody sits at the terminal in front of a serial queue, so any command that reads stdin (interactive CLI, confirmation prompt, pager) waits until the 10-minute timeout kill, and everything queued behind it waits too; scenario family — calling possibly-interactive CLI tools from any unattended single-queue executor (folder inbox, scheduled scripts, CI steps); path variants — close stdin explicitly for such commands in dropped scripts (`cmd </dev/null`), pass non-interactive flags (e.g. `--yes` / `--non-interactive`, per the tool's own docs), and give the single command a shorter deadline than the queue timeout so it fails fast and hands the queue back; failure boundary — closing stdin only cures waiting-for-input, not infinite loops, lock waits, or network waits, which still rely on the timeout kill and the log; tasks that genuinely need input do not belong in an unattended queue — pass parameters or files instead.
- **Don't call the host's own CLI from inside a script (observed 2026-12-23)**: principle — the script was launched by the host (Hammerspoon) itself, so calling the host's CLI/IPC (e.g. `hs`) from inside it makes the host wait for the script to exit while the script waits for the host to respond: a self-wait that blocks the serial queue for everything behind it, even while the heartbeat may stay fresh (`busy=true`, `current=` naming the stuck script); scenario family — any single-queue executor where the host launches tasks that can call back into the host (folder inbox, editor-plugin tasks, automation-host script steps); path variants — use host capabilities on the host-config side (Lua), or signal the host through a file, instead of calling back from a queued script; when an external tool is genuinely needed, still close stdin and set a per-command deadline shorter than the queue timeout as above; to recover, read `busy`/`current` in the heartbeat to identify the stuck script first — killing the host process can stop the heartbeat too and may not restore the queue at once, so recovery is proven by a fresh heartbeat with `busy=false` plus a probe script that runs and reads back; failure boundary — calling the host CLI from an external terminal is not this case (the caller is not a queued task); not every callback necessarily hangs, but one hang costs the whole queue, so it is not worth the gamble.
- **Declare the encoding of dropped scripts explicitly (observed 2026-12-24)**: principle — a script dropped into `inbox/` is source code carried across machines and locales; embedded interpreter code (e.g. Python in a heredoc) containing non-ASCII characters without an encoding declaration can be refused at parse time (Non-UTF-8 style errors), exiting with zero changes — this time luckily a parse-time failure that wrote nothing, whereas a run-time mojibake would have written corrupted data into files; scenario family — embedded interpreter code and non-ASCII text in any "generate a script here, execute it on another machine" channel (folder inbox, remote batch scripts, config rollout); path variants — put the encoding declaration at the very top of the embedded code (e.g. Python's `# -*- coding: utf-8 -*-`), pass `encoding="utf-8"` explicitly on file reads/writes instead of relying on locale guessing; or keep the dropped payload pure ASCII (text in a separate file / base64) and sidestep encoding entirely; after the run, still read back marker counts to confirm the text landed intact rather than as mojibake; failure boundary — declaring an encoding only fixes how bytes are interpreted, not bytes already corrupted in transit (transcoding, truncation), which needs before/after hashes or marker read-backs to catch; a clean parse-time failure is fortunate, not something to count on every time.
- **Re-read window geometry before acting; capture the region, not the whole display (observed 2026-12-30)**: principle — a dropped script that screenshots or synthesizes clicks acts on coordinates sampled earlier; if the window moves or resizes between sampling and action, the coordinates are stale and the click's landing spot is unknowable, and a full-display capture can fail outright while a capture of the window's own region succeeds; scenario family — any unattended script screenshotting or synthesizing input on a window (mirroring window, app window, VM console); path variants — re-read the window geometry immediately before the action and abort instead of clicking if it differs from the sample; capture the window rectangle rather than the whole display; capture or read back state again after the action so a before/after pair proves the effect; failure boundary — stable geometry does not mean the window has focus, permissions suffice, or the platform accepts synthetic input; protected windows may capture black and synthetic input may be refused; re-reading only narrows the race — if the window keeps moving, wait for stillness or use an accessibility/API route instead.
- **The executor PATH is minimal; not finding a tool does not mean it is not installed (observed 2026-12-30)**: principle — a dropped script is not started from a login shell; it inherits the host process's minimal PATH (measured here as only `/usr/bin:/bin:/usr/sbin:/sbin`), without user directories such as `~/bin` or `/opt/homebrew/bin`; so `command -v <tool>` finds nothing and the script reports "not installed", while the tool is in fact installed in a non-PATH directory and may even be logged in and usable — mistaking "not on PATH" for "does not exist" leads to declaring a blockage and asking a human to log in or reinstall for nothing; scenario family — any unattended script launched by a GUI host, timer, or service manager (folder inbox, cron, launchd, CI) that calls user-installed command-line tools; path variants — extend PATH explicitly at the top of the script (e.g. `export PATH="$HOME/bin:/opt/homebrew/bin:$PATH"`, adjusted to where tools actually live on that machine), or call the tool by absolute path after verifying it exists (`[ -x "$HOME/bin/gh" ]`); before declaring "tool missing / channel blocked", inventory the usual non-PATH locations (`~/bin`, `/usr/local/bin`, package-manager prefixes, app-bundled CLIs) and existing logged-in identities; failure boundary — fixing PATH only fixes discoverability, not a tool that is logged out, under-permissioned, or the wrong version; adding user directories to PATH also widens the surface for same-named programs to run first, so add only directories you trust and still confirm critical tools by absolute path or a version read-back.
- **Poll to get results.** No push notifications — check `heartbeat.txt` for liveness first, then `out/` or the `done` lines in `executor.log`.
- **Same name, overwritten log.** See the unique-naming tip under Usage.
- **macOS only.** Built on Hammerspoon; no Windows/Linux version.
- **Permissions are Hammerspoon's.** Scripts run with Hammerspoon's TCC permissions; without Full Disk Access for it, `~/Library/Containers`, Group Containers, Mail/Messages, browser profiles and Trash are unreadable or under-measured. Before whole-disk cleanup/inventory, check permissions or use the system Storage breakdown — don't conclude those areas hold nothing from executor readings alone.

## Security

**Read [SECURITY.md](SECURITY.md) before installing.** The one-line version: anyone who can write to `inbox/` can run arbitrary commands on your machine, as you. Use it only on your own machine, and never put `inbox/` inside a synced or shared folder.

## Disclaimer & license

- Independent personal open-source project; not affiliated with Meta, Anthropic, Hammerspoon, or any IDE or service mentioned. Product names are used only to describe the use case.
- Provided as-is, without warranty. What gets executed on your machine is your responsibility — the full script and output archives exist precisely so you can audit it.
- License: [MIT](LICENSE).
