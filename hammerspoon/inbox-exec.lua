-- inbox-exec —— 给 AI 助手的「文件夹信箱」执行器（Hammerspoon 模块）
--
-- 解决的问题：AI 助手（如 Muse）能读写你 Mac 上的文件，却没有终端可用，
-- 过去只能借 Kiro / Antigravity 这类 IDE 的集成终端来跑命令，又重又脆。
-- 这个执行器给助手一个投纸条的信箱：把 .sh 脚本投进 inbox/，它自动执行，
-- 结果回条写进 out/，脚本原件归档到 done/，全程有 executor.log 记账。
-- 不依赖任何 IDE、不需要 SSH、不开任何网络端口。
--
-- 机制（与作者自用版逐项一致，仅根目录改为可配置）：
--   * hs.pathwatcher 盯 inbox + 每 scanInterval 秒兜底扫描一次；
--   * 文件必须连续两次扫描大小不变（确认写完了）才执行，防止读到半截脚本；
--   * 一次只跑一个脚本（串行），stdout+stderr 实时追加到 out/<同名>.log；
--   * 单脚本超过 timeout 秒自动杀掉；
--   * 只执行 inbox 里的 .sh 文件，不监听任何其他目录。
--
-- 异常路径加固（v0.1.0 首发前修复，依 REVIEW.md 的 P1 清单）：
--   * 超时定时器绑定到具体任务实例：到点先核对「仍在跑的就是这个任务」
--     才动手，不读全局当前任务，不会误杀已经接棒的下一个任务；
--   * 超时改为整棵进程树击杀：先 SIGTERM，killGrace 秒后仍不退就升级
--     SIGKILL（hs.task 的子进程与 Hammerspoon 同属一个进程组，不能按
--     进程组号直接下杀手——会误伤 Hammerspoon 本身，故按进程树等效
--     实现「整组击杀」，效果一致：主进程与全部子孙进程一并终止）；
--   * execBusy 看门狗：任务占用超过硬上限（timeout + killGrace +
--     watchdogMargin）仍未收尾，强制击杀并复位队列、记 watchdog-reset
--     日志——队列永远能自恢复，不靠人工救场；
--   * 认领标记 + 启动对账：任务开跑前先在 claims/ 落认领标记，正常
--     完成时清掉；执行器（重）启动时先对账，遗留的未完成标记对应的
--     脚本一律判为孤儿，移入 done/ 并记 orphaned 日志，绝不直接重跑
--     （防止非幂等脚本被重复执行）；
--   * executor.log 的 start 行带脚本内容 sha256，事后可核对跑的到底
--     是哪一版脚本；
--   * 归档进 done/ 时若同名已存在，归档名加时间戳后缀，不覆盖旧档。

-- ===== 配置区（按需改这里）=====
local CONFIG = {
  root = os.getenv("HOME") .. "/inbox-exec", -- 信箱根目录，下面含 inbox/ done/ out/
  scanInterval = 2,                          -- 兜底扫描间隔（秒）
  timeout = 600,                             -- 单脚本最长运行时间（秒）
  killGrace = 5,                             -- 超时后 SIGTERM 的宽限期（秒），过后升级 SIGKILL
  watchdogMargin = 25,                       -- 看门狗硬上限 = timeout + killGrace + 本余量（秒）
  watchdogInterval = 5,                      -- 看门狗巡查间隔（秒）
  heartbeatInterval = 30,                    -- 心跳文件写入间隔（秒）
}

local EXEC_ROOT = CONFIG.root
local EXEC_INBOX = EXEC_ROOT .. "/inbox"
local EXEC_DONE = EXEC_ROOT .. "/done"
local EXEC_OUT = EXEC_ROOT .. "/out"
local EXEC_CLAIMS = EXEC_ROOT .. "/claims"
local EXEC_LOG = EXEC_ROOT .. "/executor.log"
local EXEC_HEARTBEAT = EXEC_ROOT .. "/heartbeat.txt"
local EXEC_TIMEOUT = CONFIG.timeout
local EXEC_KILL_GRACE = CONFIG.killGrace
local EXEC_HARD_LIMIT = CONFIG.timeout + CONFIG.killGrace + CONFIG.watchdogMargin

-- 目录不存在就建出来（首次加载时）
for _, d in ipairs({ EXEC_ROOT, EXEC_INBOX, EXEC_DONE, EXEC_OUT, EXEC_CLAIMS }) do
  hs.fs.mkdir(d)
end

local execBusy = false
local execCurrent = nil -- 当前任务实例（job 表）；超时/看门狗动手前都只认它核对身份
local execSizes = {}
local execJobSeq = 0

local function execLog(msg)
  local f = io.open(EXEC_LOG, "a")
  if f then f:write(os.date("%Y-%m-%d %H:%M:%S") .. " " .. msg .. "\n"); f:close() end
end

-- 心跳：固定间隔把「执行器还活着」写进 heartbeat.txt，
-- 含时间戳、是否忙碌、当前任务名，供投递方投前探活与健康巡检读取
local function execHeartbeat()
  local f = io.open(EXEC_HEARTBEAT, "w")
  if f then
    f:write(string.format("timestamp=%s\nbusy=%s\ncurrent=%s\n",
      os.date("%Y-%m-%d %H:%M:%S"), tostring(execBusy),
      (execCurrent and execCurrent.name) or ""))
    f:close()
  end
end

-- 脚本内容的 sha256（读不到文件时返回占位串，不阻断执行）
local function execSha256(path)
  local f = io.open(path, "rb")
  if not f then return "unreadable" end
  local data = f:read("*a")
  f:close()
  if not data then return "unreadable" end
  return hs.hash.SHA256(data)
end

-- 归档名：done/ 里同名已存在时加时间戳后缀（再撞名加序号），绝不覆盖旧档
local function execArchiveName(name)
  if not hs.fs.attributes(EXEC_DONE .. "/" .. name) then return name end
  local base = name:gsub("%.sh$", "")
  local stamp = os.date("%Y%m%d-%H%M%S")
  local candidate = string.format("%s-%s.sh", base, stamp)
  local n = 2
  while hs.fs.attributes(EXEC_DONE .. "/" .. candidate) do
    candidate = string.format("%s-%s-%d.sh", base, stamp, n)
    n = n + 1
  end
  return candidate
end

-- 把脚本移入 done/ 留档，返回最终归档文件名
local function execArchive(path, name)
  local dest = execArchiveName(name)
  os.rename(path, EXEC_DONE .. "/" .. dest)
  return dest
end

-- 认领标记：claims/<脚本名>.claim，任务开跑前落、正常收尾时清
local function execClaimPath(name)
  return EXEC_CLAIMS .. "/" .. name .. ".claim"
end

local function execClaimWrite(job)
  local f = io.open(execClaimPath(job.name), "w")
  if f then
    f:write(string.format("claimed_at=%s\njob=%d\nsha256=%s\n",
      os.date("%Y-%m-%d %H:%M:%S"), job.id, job.sha256))
    f:close()
  else
    execLog("warn claim-marker-failed " .. job.name)
  end
end

local function execClaimClear(job)
  os.remove(execClaimPath(job.name))
end

-- 收集某进程的全部后代 PID（带深度上限与已访集合，防异常进程树失控）
local function execDescendants(pid)
  local result, seen = {}, { [pid] = true }
  local function walk(p, depth)
    if depth > 10 then return end
    local out = hs.execute("/usr/bin/pgrep -P " .. tostring(p))
    if type(out) ~= "string" then return end
    for num in out:gmatch("%d+") do
      local child = tonumber(num)
      if child and not seen[child] then
        seen[child] = true
        result[#result + 1] = child
        walk(child, depth + 1)
      end
    end
  end
  walk(pid, 0)
  return result
end

-- 对整棵进程树发信号：先杀后代、最后杀主进程，
-- 免得主进程先死、子进程被系统收养后漏网
local function execKillTree(pid, sig)
  if not pid or pid <= 0 then return end
  local kids = execDescendants(pid)
  for i = #kids, 1, -1 do
    os.execute(string.format("/bin/kill -%s %d 2>/dev/null", sig, kids[i]))
  end
  os.execute(string.format("/bin/kill -%s %d 2>/dev/null", sig, pid))
end

local function execRun(path)
  local name = path:match("([^/]+)$")
  local base = name:gsub("%.sh$", "")
  local logPath = EXEC_OUT .. "/" .. base .. ".log"
  execJobSeq = execJobSeq + 1
  local job = {
    id = execJobSeq,
    name = name,
    path = path,
    logPath = logPath,
    sha256 = execSha256(path),
    startedAt = os.time(),
    settled = false, -- 是否已收尾记账（正常完成 / 看门狗接管，二选一，只认领一次）
    task = nil,
    pid = nil,
  }
  execBusy = true
  execCurrent = job
  -- 先落认领标记再开跑：执行器若中途死掉或被重载，重启对账靠它认账
  execClaimWrite(job)
  execLog(string.format("start %s sha256=%s", name, job.sha256))
  local lf = io.open(logPath, "w")
  if lf then lf:write("=== " .. name .. " started " .. os.date("%Y-%m-%d %H:%M:%S") .. " ===\n"); lf:close() end
  local task = hs.task.new("/bin/bash", function(code, _, _)
    -- 身份核对：任务若已被看门狗接管收尾，迟到的回调直接忽略——
    -- 不许它清掉后来接棒任务的状态，更不许重复记账、重复归档
    if job.settled then return end
    job.settled = true
    local cf = io.open(logPath, "a")
    if cf then cf:write("=== exit " .. tostring(code) .. " at " .. os.date("%Y-%m-%d %H:%M:%S") .. " ===\n"); cf:close() end
    execLog(string.format("done %s exit=%s", name, tostring(code)))
    execArchive(path, name)
    execClaimClear(job)
    execSizes[path] = nil
    if execCurrent == job then execCurrent = nil end
    execBusy = false
  end, function(_, stdOut, stdErr)
    local sf = io.open(logPath, "a")
    if sf then
      if stdOut and #stdOut > 0 then sf:write(stdOut) end
      if stdErr and #stdErr > 0 then sf:write(stdErr) end
      sf:close()
    end
    return true
  end, { path })
  job.task = task
  if task then
    task:start()
    job.pid = task:pid()
    -- 超时定时器绑定本任务实例（闭包捕获 job 与其句柄）：
    -- 到点先核对「仍未收尾、且当前任务就是这个实例」才动手，不读全局当前任务
    job.timeoutTimer = hs.timer.doAfter(EXEC_TIMEOUT, function()
      if job.settled or execCurrent ~= job then return end
      execLog("timeout-kill " .. name)
      execKillTree(job.pid, "TERM")
      -- 宽限期后仍不退：升级 SIGKILL（同样先核对身份）
      job.killTimer = hs.timer.doAfter(EXEC_KILL_GRACE, function()
        if job.settled or execCurrent ~= job then return end
        if job.task and job.task:isRunning() then
          execLog("timeout-kill-escalated " .. name)
          execKillTree(job.pid, "KILL")
        end
      end)
    end)
  else
    execLog("error cannot-create-task " .. name)
    job.settled = true
    execClaimClear(job)
    execCurrent = nil
    execBusy = false
  end
end

local function execScan()
  if execBusy then return end
  local iter, dirObj = hs.fs.dir(EXEC_INBOX)
  if not iter then return end
  for name in iter, dirObj do
    if name:sub(-3) == ".sh" and name:sub(1, 1) ~= "." then
      local path = EXEC_INBOX .. "/" .. name
      local attr = hs.fs.attributes(path)
      local size = attr and attr.size or -1
      if execSizes[path] ~= nil and execSizes[path] == size then
        execRun(path)
        return
      end
      execSizes[path] = size
    end
  end
end

-- execBusy 看门狗：任务占用超过硬上限仍未收尾（回调丢失、进程树杀不净等
-- 极端情况），强制击杀并复位队列——队列永远能自恢复，不靠人工救场
local function execWatchdog()
  local job = execCurrent
  if not execBusy or not job or job.settled then return end
  local elapsed = os.time() - job.startedAt
  if elapsed <= EXEC_HARD_LIMIT then return end
  job.settled = true -- 先认领收尾权，迟到的完成回调会被身份核对挡掉
  if job.timeoutTimer then pcall(function() job.timeoutTimer:stop() end) end
  if job.killTimer then pcall(function() job.killTimer:stop() end) end
  execKillTree(job.pid, "KILL")
  local cf = io.open(job.logPath, "a")
  if cf then cf:write("=== watchdog reset at " .. os.date("%Y-%m-%d %H:%M:%S") .. " (task never settled) ===\n"); cf:close() end
  local dest = execArchive(job.path, job.name)
  execClaimClear(job)
  execSizes[job.path] = nil
  execLog(string.format("watchdog-reset %s busy=%ds limit=%ds archived=done/%s",
    job.name, elapsed, EXEC_HARD_LIMIT, dest))
  execCurrent = nil
  execBusy = false
end

-- 启动对账：claims/ 里遗留的认领标记 = 上一届执行器开跑后没收尾的任务。
-- 对应脚本若还在 inbox，一律判为孤儿：移入 done/ 留档并记 orphaned，
-- 绝不直接重跑（防非幂等脚本被重复执行）；脚本已不在 inbox 的只清标记。
local function execReconcile()
  local iter, dirObj = hs.fs.dir(EXEC_CLAIMS)
  if not iter then return end
  local pending = {}
  for entry in iter, dirObj do
    if entry:sub(-6) == ".claim" then pending[#pending + 1] = entry end
  end
  for _, entry in ipairs(pending) do
    local script = entry:sub(1, -7) -- 去掉 ".claim" 后缀即脚本名
    local markerPath = EXEC_CLAIMS .. "/" .. entry
    local claimed = "?"
    local mf = io.open(markerPath, "r")
    if mf then
      local content = mf:read("*a") or ""
      mf:close()
      claimed = content:match("claimed_at=(%S+)") or "?"
    end
    local src = EXEC_INBOX .. "/" .. script
    if hs.fs.attributes(src) then
      local dest = execArchive(src, script)
      execSizes[src] = nil
      execLog(string.format("orphaned %s claimed=%s moved-to=done/%s (not re-run)", script, claimed, dest))
    else
      execLog(string.format("orphaned %s claimed=%s marker-cleared (script already archived)", script, claimed))
    end
    os.remove(markerPath)
  end
end

-- 先对账再开扫：孤儿脚本必须在第一轮扫描之前处理掉，否则会被当新脚本重跑
execReconcile()

-- watcher / timer 存进全局表防止被 Lua 垃圾回收（与自用版用全局变量同理）
_G.INBOX_EXEC = _G.INBOX_EXEC or {}
INBOX_EXEC.watcher = hs.pathwatcher.new(EXEC_INBOX, function() hs.timer.doAfter(1.5, execScan) end)
INBOX_EXEC.watcher:start()
INBOX_EXEC.scanner = hs.timer.doEvery(CONFIG.scanInterval, execScan)
INBOX_EXEC.watchdog = hs.timer.doEvery(CONFIG.watchdogInterval, execWatchdog)
INBOX_EXEC.heartbeat = hs.timer.doEvery(CONFIG.heartbeatInterval, execHeartbeat)
execHeartbeat()
execLog("executor started")
hs.printf("inbox-exec: folder executor loaded (root=%s)", EXEC_ROOT)
