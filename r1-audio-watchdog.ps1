# R1 音频看门狗 —— 让 Windows -> R1 的 AirPlay 声音流持续在线
#
# 背景：Stream To Speaker 0.2.0 存在静默退出 bug（进程无日志、无崩溃事件、
# 内置 watcher 不可靠），表现为放歌中途突然无声且不会自动恢复。
# 本脚本作为独立看门狗自动拉起，实测掐断后约 12 秒恢复会话。
#
# 原理：每 6 秒检查一次「是否存在到 R1 RAOP 端口 52244 的已建立 TCP 连接」
# （= AirPlay 会话健康）。失败 1 次即清掉残留实例并重启 Stream To Speaker；
# 45 秒内新启动的实例享有宽限期，不会在握手期间被误杀。
# Stream 虚拟扬声器的端点 GUID 会在会话健康时自动学习，无需手填。
#
# 智能让路：切换默认输出到耳机/本地设备时自动停手（读 Stream 日志中
# 「Windows' output is now …」的最后一条判断）；切回 R1 的虚拟扬声器后
# 约 12~15 秒自动恢复。极端情况（恰逢程序已死的空档插耳机）可能拉回一次，
# 在音量菜单再点一次耳机即可。
#
# 部署：用任务计划程序创建「登录时」触发的任务，操作为
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "本脚本完整路径"
# 任务设置：按需允许失败重启（每 1 分钟，上限 999 次），无执行时限。
# 动作日志：%LOCALAPPDATA%\StreamToSpeaker\watchdog.log
#
# 注意：$playerArgs 中的扬声器名称与 $raopPort 需与你的 R1 实际值一致
#（名称见 Stream 列表；RAOP 端口可用 mDNS 查询 _raop._tcp 获得，本机 R1 为 52244）。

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

# 会话健康时（当前到 R1 的 TCP 连接存在），日志里最后一条输出切换指向的就是
# Stream 虚拟扬声器端点，据此自动学习其 GUID。
function Get-LastOutputGuid {
    try {
        if (-not (Test-Path -LiteralPath $appLogPath)) { return $null }
        $last = Select-String -LiteralPath $appLogPath -Pattern "Windows' output is now \{0\.0\.0\.00000000\}\.\{([0-9a-f-]+)\}" | Select-Object -Last 1
        if ($last) { return $last.Matches[0].Groups[1].Value }
    } catch {}
    return $null
}

# 用户是否仍想要 R1 出声：最后一条输出切换指向 Stream 端点 = 想要 R1；
# 指向耳机/本地设备 = 让路。未学习到 GUID 前默认守护。
function Test-UserWantsR1([bool]$sessionLive) {
    $guid = Get-LastOutputGuid
    if (-not $guid) { return $true }
    if (-not $streamEndpointGuid) {
        if ($sessionLive) { $script:streamEndpointGuid = $guid }
        return $true
    }
    return ($guid -eq $streamEndpointGuid)
}

Watchdog-Log 'watchdog started'
$failCount = 0
$loop = 0
while ($true) {
    try {
        $loop++
        $conn = Get-NetTCPConnection -RemotePort $raopPort -State Established -ErrorAction SilentlyContinue
        $procs = @(Get-Process stream-to-speaker -ErrorAction SilentlyContinue)
        $newest = $null
        if ($procs.Count -gt 0) {
            try { $newest = ($procs | Sort-Object StartTime -Descending | Select-Object -First 1) } catch {}
        }
        $inGrace = $false
        if ($newest) {
            try { $inGrace = ((Get-Date) - $newest.StartTime).TotalSeconds -lt $gracePeriodSeconds } catch {}
        }

        if (-not (Test-UserWantsR1 ([bool]$conn))) {
            if ($failCount -ne 0) { Watchdog-Log 'standing down: default output is not the R1 endpoint' }
            $failCount = 0
        } elseif ($conn) {
            if ($failCount -ne 0) { Watchdog-Log ("healthy again (loop {0})" -f $loop) }
            $failCount = 0
        } elseif ($procs.Count -gt 0 -and $inGrace) {
            # 刚启动，握手中，宽限期内不动作
        } else {
            $failCount++
            Watchdog-Log ("unhealthy: fail={0} procs={1} (loop {2})" -f $failCount, $procs.Count, $loop)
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
    } catch {
        Watchdog-Log ("loop error: " + $_.Exception.Message)
    }
    Start-Sleep -Seconds $intervalSeconds
}
