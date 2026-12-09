# 安全说明 / Security Policy

## 先说本质（不粉饰）/ The honest version first

**`inbox-exec` 的本质是一个本地代码执行入口：谁能往 `~/inbox-exec/inbox/` 写文件，谁就能在你的机器上、以你的登录身份、跑任意命令。**

这不是漏洞，这是它的工作原理——它就是为「让一个你信任的程序（例如你的 AI 助手）替你跑命令」而设计的。但也正因为如此，它的安全边界必须说清楚：

> **信任边界不在网络上，而在文件系统上。`inbox/` 目录的写权限，就是这台机器的命令执行权。**

**In one sentence:** `inbox-exec` is, by design, a local code-execution endpoint. **Anyone who can write a file into `~/inbox-exec/inbox/` can run arbitrary commands on your machine, as you.** The trust boundary is the file system: write access to `inbox/` *is* command execution on your Mac.

---

## 适用范围 / When this is (and is not) appropriate

**适用：**

- 你自己的机器、你自己的用户账户；
- 投递脚本的一方是你信任的——你本人，或受你委托、且其行为你能审计的 AI 助手 / 自动化工具；
- 机器本身有正常的账户安全：强密码、锁屏、FileVault 开启。

**不适用：**

- 多人共用的机器上，有其他本地用户能写你的家目录时；
- 你无法审计投递方行为的场景；
- 把执行结果或脚本本身当秘密、又把日志同步到第三方网盘的场景。

**Appropriate:** your own machine and account, with a trusted sender (you, or an AI assistant/automation acting for you whose work you can audit), on a Mac with normal account hygiene (strong password, lock screen, FileVault on).
**Not appropriate:** shared machines where other local users can write into your home directory, or any setup where you cannot audit what gets submitted.

---

## 红线规则 / Hard rules

1. **绝不要把 `inbox/`（或整个 `~/inbox-exec/`）放进任何同步或共享目录**——包括但不限于 iCloud Drive、Dropbox、Google Drive、OneDrive、Syncthing、坚果云、局域网共享文件夹、NFS/SMB 挂载点。放在那里，等于「任何能往那个网盘写文件的人/设备，都能在你 Mac 上执行命令」。
2. **保持目录权限为默认私有**。不要 `chmod 777`，不要为了「方便」放开家目录权限。可以随时自查：

   ```bash
   ls -ld ~ ~/inbox-exec ~/inbox-exec/inbox
   ```

   属主应该是你本人，且不应有 group/other 的写权限。
3. **`~/.hammerspoon/init.lua` 同样是要害文件**。它本身就是 Hammerspoon 启动时执行的代码；能改它的人等同于能改执行器。保护好你的账户，等于保护好它。
4. **脚本里不要硬写密钥、密码、令牌**。脚本原件会被原样存进 `done/`，输出会原样存进 `out/`——写进去的秘密会以明文长期躺在磁盘上。需要凭据时，让脚本去读钥匙串（Keychain）或受控的环境，而不是把秘密写进脚本。
5. **把日志当敏感数据看**。`out/*.log` 和 `executor.log` 会记录命令的全部输出，其中可能包含路径、账号信息、命令回显的敏感内容。不要随手把它们发到公开场合；排查问题需要贴日志时，先检查一遍内容。

**In English:** never place `inbox/` inside any synced or shared folder (iCloud Drive, Dropbox, Google Drive, OneDrive, Syncthing, LAN shares, NFS/SMB mounts) — that would hand code execution to anyone who can write to that share. Keep default private permissions (never `chmod 777`). Treat `~/.hammerspoon/init.lua` as equally sensitive: it is code Hammerspoon runs at startup. Never hard-code secrets into scripts — scripts are archived verbatim in `done/` and outputs in `out/`. Treat logs as sensitive data.

---

## 审计设计 / Auditability by design

这个工具特意把「黑盒」降到最低，出事或存疑时你可以逐件对账：

- `done/` —— **每一支被执行过的脚本原件**，全量留档，不删不改；
- `out/*.log` —— 每支脚本的完整 stdout + stderr，含头尾的时间与 exit 码标记；
- `executor.log` —— 执行器账本：每次启动、每支脚本的开始、完成（带 exit 码）、超时强杀，逐行带时间戳。

如果你怀疑有脚本被偷偷投递过：先看 `executor.log` 的 `start` 行，再到 `done/` 里找同名原件，那就是实际被执行的内容，一字不差。

**By design, nothing is hidden:** `done/` keeps every executed script verbatim, `out/` keeps full output with exit codes, and `executor.log` timestamps every start/finish/timeout. If you suspect something ran without your knowledge, match the `start` lines in `executor.log` against the same-named files in `done/`.

---

## 它不做什么 / What it does not do

- **不监听任何网络端口**，不接受远程连接，不包含任何网络服务代码；
- **不加密、不沙箱、不降权**：脚本以你的完整用户权限运行，能读你能读的文件、改你能改的东西、联网（如果脚本自己要联网）。它不会替你判断一支脚本是否安全；
- **不验证投递者身份**：没有签名、没有口令、没有白名单。文件系统权限就是唯一的门。

**It opens no network port and accepts no remote connections. It does not sandbox, encrypt, or drop privileges: scripts run with your full user rights. It does not authenticate submitters — file-system permissions are the only gate.**

---

## 降低风险的可选做法 / Optional hardening

- **用完即拆**：不再需要时运行 `./uninstall.sh`，执行入口即被彻底移除（托管配置段与运行目录都会删掉；想保留审计档案先备份 `~/inbox-exec/`）。
- **定期扫一眼账本**：偶尔翻一下 `executor.log`，`start` 的条数应当和你预期的投递次数对得上。
- **给脚本起唯一名字**：带时间戳命名便于对账，也避免同名日志互相覆盖。
- **敏感操作不要走它**：涉及付款、删库、改凭据这类不可逆动作，回到你亲手确认的老路上——这个工具的定位是省去日常跑命令的摩擦，不是替你做高风险决定。

---

## 报告安全问题 / Reporting a vulnerability

如果你发现本项目本身的安全问题（例如安装脚本的不当权限处理、托管段写入逻辑的缺陷），请通过本仓库的 GitHub Security Advisories 私下报告，不要开公开 issue 讨论可利用细节。

Please report security issues in the project itself (e.g. unsafe permission handling in the installer, flaws in the managed-config-block logic) privately via this repository's GitHub Security Advisories, rather than in a public issue.
