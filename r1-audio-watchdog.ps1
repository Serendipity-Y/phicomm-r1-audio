# R1 音频看门狗 —— 让 Windows -> R1 的 AirPlay 声音流持续在线
#
# 背景：Stream To Speaker 0.2.0 存在两类稳定性问题：
# 1) 静默退出 bug（进程无日志、无崩溃事件直接消失）；
# 2) 切换默认输出（如插耳机）时可能崩溃（0xC0000005 / 0xC0000374），
#    其内置 watcher 崩溃后会记录 "giving up" 并留下带 --watch 的残骸进程。
# 本脚本作为独立看门狗自动拉起，实测掐断后约 12 秒恢复会话。
#
# 判定逻辑（每 6 秒一轮）：
# - 存在到 R1 RAOP 端口的已建立 TCP 连接 = 健康，不动作。
# - 无连接 + 主程序存活 + 默认输出不在 R1 虚拟扬声器 = 用户切到了耳机/本机：
#   让路，不抢声音。程序死后日志里的输出记录会过期，因此该判定只在
#   主程序存活时生效——程序已死（或只剩 watcher 残骸）一律拉起，
#   避免「崩溃 + 过期耳机记录」组合导致的永久无声死角。
# - 45 秒内新启动的主程序视为握手宽限期，不会被判死。
# - 失败 1 次即清掉全部实例（含残骸）并重启，约 6 秒内重建会话。
#
# 智能让路：切默认输出到耳机/本地设备时自动停手；切回 R1 的虚拟扬声器后
# 约 12~15 秒自动恢复。注意：若恰逢程序已死的空档插耳机，看门狗可能先
# 拉回一次 R1，在音量菜单再点一次耳机即可。
#
# 部署：用任务计划程序创建「登录时」触发的任务，操作为
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "本脚本完整路径"
# 任务设置：允许失败后每 1 分钟重启（上限 999 次）、无执行时限，
# 使看门狗自身异常也能被调度器拉起。
# 动作日志：%LOCALAPPDATA%\StreamToSpeaker\watchdog.log
#
# 注意：$playerArgs 中的扬声器名称与 $raopPort 需与你的 R1 实际值一致
#（名称见 Stream 列表；RAOP 端口可用 mDNS 查询 _raop._tcp 获得，本机 R1 为 52244）。
# Stream 虚拟扬声器的端点 GUID 会在会话健康时自动学习，无需手填。

$exe = 'D:\Stream To Speaker\stream-to-speaker.exe'
$playerArgs = @('--startup','--player','Airplay-r1','--no-discovery','--no-sendspin')
$raopPort = 52244
$gracePeriodSeconds = 45
$intervalSeconds = 6
$requiredFails = 1
$logFile = Join-Path $env:LOCALAPPDATA 'StreamToSpeaker\watchdog.log'
$appLogPath = Join-Path $env:LOCALAPPDATA 'StreamToSpeaker\stream-to-speaker.log'
$streamEndpointGuid = ''   # Stream 虚拟扬声器端点 GUID，会话健康时自动学习

function Watchdog-Log([string]$text) {
    try {
        $line = '{0} {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $text
        Add-Content -LiteralPath $logFile -Value $line -ErrorAction SilentlyContinue
    } catch {}
}

# 取程序日志中最后一条「Windows' output is now …」的端点 GUID。
# 只在主程序存活时有意义（程序死了这条记录会过期）。
function Get-LastOutputGuid {
    try {
        if (-not (Test-Path -LiteralPath $appLogPath)) { return $null }
        $last = Select-String -LiteralPath $appLogPath -Pattern "Windows' output is now \{0\.0\.0\.00000000\}\.\{([0-9a-f-]+)\}" | Select-Object -Last 1
        if ($last) { return $last.Matches[0].Groups[1].Value }
    } catch {}
    return $null
}

Watchdog-Log 'watchdog started'
$failCount = 0
$loop = 0
while ($true) {
    try {
        $loop++
        $conn = Get-NetTCPConnection -RemotePort $raopPort -State Established -ErrorAction SilentlyContinue
        $procs = @(Get-Process stream-to-speaker -ErrorAction SilentlyContinue)
        # 主程序 = 命令行不含 --watch 的实例（崩溃后 watcher 残骸带 --watch）
        $mainProcs = @()
        $newest = $null
        if ($procs.Count -gt 0) {
            $mainProcs = @(Get-CimInstance Win32_Process -Filter "Name='stream-to-speaker.exe'" |
                Where-Object { $_.CommandLine -notmatch '--watch' })
            if ($mainProcs.Count -gt 0) {
                try { $newest = ($mainProcs | Sort-Object CreationDate -Descending | Select-Object -First 1) } catch {}
            }
        }
        $inGrace = $false
        if ($newest) {
            try { $inGrace = ((Get-Date) - $newest.CreationDate).TotalSeconds -lt $gracePeriodSeconds } catch {}
        }

        if ($conn) {
            # 会话健康；顺便学习当前输出端点即 Stream 端点的 GUID
            if (-not $streamEndpointGuid) {
                $g = Get-LastOutputGuid
                if ($g) { $script:streamEndpointGuid = $g }
            }
            if ($failCount -ne 0) { Watchdog-Log ("healthy again (loop {0})" -f $loop) }
            $failCount = 0
        } elseif ($mainProcs.Count -gt 0) {
            $g = Get-LastOutputGuid
            $onStream = if ($streamEndpointGuid) { ($g -eq $streamEndpointGuid) } else { $true }
            if (-not $onStream) {
                # 主程序活着且自己把声音切到了耳机/本机——尊重用户选择
                if ($failCount -ne 0) { Watchdog-Log 'standing down: sound moved to another output' }
                $failCount = 0
            } elseif ($inGrace) {
                # 新启动实例握手中
            } else {
                # 存活但会话丢了（输出仍在 R1 端点）——重启重建
                $failCount++
                Watchdog-Log ("unhealthy: fail={0} procs={1} main={2} (loop {3})" -f $failCount, $procs.Count, $mainProcs.Count, $loop)
                if ($failCount -ge $requiredFails) {
                    Watchdog-Log ("restarting stream-to-speaker (procs={0})" -f $procs.Count)
                    foreach ($p in $procs) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
                    Start-Sleep -Seconds 2
                    Start-Process -FilePath $exe -ArgumentList $playerArgs
                    $failCount = 0
                    Start-Sleep -Seconds 8   # 等握手完成再进入下一轮判断
                    continue
                }
            }
        } else {
            # 程序已死（或只剩 watcher 残骸）——一律拉起，
            # 不信日志里过期的输出记录（曾导致永久无声死角）
            $failCount++
            Watchdog-Log ("unhealthy: fail={0} procs={1} main=0 (loop {2})" -f $failCount, $procs.Count, $loop)
            if ($failCount -ge $requiredFails) {
                Watchdog-Log ("restarting stream-to-speaker (procs={0})" -f $procs.Count)
                foreach ($p in $procs) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
                Start-Sleep -Seconds 2
                Start-Process -FilePath $exe -ArgumentList $playerArgs
                $failCount = 0
                Start-Sleep -Seconds 8
                continue
            }
        }
    } catch {
        Watchdog-Log ("loop error: " + $_.Exception.Message)
    }
    Start-Sleep -Seconds $intervalSeconds
}
