# R1 音频看门狗 v3 —— 让 Windows -> R1 的 AirPlay 声音流持续在线
#
# 背景：Stream To Speaker 0.2.0 存在三类问题：
# 1) 静默退出 bug（进程无日志、无崩溃事件直接消失）；
# 2) 切换默认输出（如插耳机）时可能崩溃（0xC0000005 / 0xC0000374），
#    其内置 watcher 崩溃后会记录 "giving up" 并留下带 --watch 的残骸进程；
# 3) 只在「观察到 Windows 默认输出发生变化」时才发起 AirPlay 握手——若启动时
#    输出已经是 Stream 虚拟端点，它会一直卡在 "found ...; connecting" 而不发送
#    RTSP（接收端能看到 TCP 连接建立并分配端口，但收不到 OPTIONS）。
#
# v3 在 v2 基础上解决两个在演练中发现的问题：
# (a) 恢复顺序必须是「先启动 app，再切换输出唤醒」，不能先切输出再启动；
# (b) 判断当前输出不再依赖程序日志（程序不记录变化时该记录会过期，导致
#     看门狗在输出其实在 R1 时误判为「用户切了耳机」而永久让路），改为直接
#     读取 Windows 当前默认端点（set-default-audio.py --get）。
#
# 判定逻辑（每 6 秒一轮）：
# - 存在到 R1 RTSP 端口的已建立 TCP 连接 = 健康，不动作。RTSP 端口与 R1 地址
#   从程序日志的最近一条「session up … (RTSP)」行解析（接收端重启后可能换端口），
#   尚无会话记录时回退到默认值。
# - 无连接 + R1 端口不可达 = R1 接收端故障（com.droidlogic.mediacenter 崩溃后
#   Android 记录 "Service crashed 2 times, stopping" 不再重启它，RAOP 端口永久消失，
#   表现为重连全部 os error 10061）：通过无线 ADB 拉起接收端，60 秒冷却。
# - 无连接 + 端口可达 + 默认输出不在 R1 虚拟扬声器 = 用户切到了耳机/本机：
#   让路，不抢声音。
# - 无连接 + 端口可达 + 输出在 R1 + 程序已死（或只剩 watcher 残骸）：重启程序。
# - 无连接 + 端口可达 + 输出在 R1 + 程序存活：多半卡在 "connecting"，先切换一次
#   输出把它唤醒（最多 2 次），仍无效再重启。
#
# 可移植性：自动探测 Stream To Speaker 的安装路径（默认位置与 D:\ 均会尝试）；
# R1 地址与 RTSP 端口从日志解析；Stream 虚拟扬声器端点 GUID 按名称自动探测。
# 按你的设备改 $playerArgs 中的扬声器名称即可（见仓库 README）。
#
# 依赖：Windows、PowerShell 5.1+、Python 3（供 set-default-audio.py 使用）、
# platform-tools（adb，用于接收端恢复）。缺少 python 或 adb 时看门狗仍会运行，
# 只是相应能力被禁用并写入日志。
#
# 部署：用任务计划程序创建「登录时」触发的任务，操作为
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "本脚本完整路径"
# 任务设置：允许失败后每 1 分钟重启（上限 999 次）、无执行时限，
# 使看门狗自身异常也能被调度器拉起。
# 动作日志：%LOCALAPPDATA%\StreamToSpeaker\watchdog.log

$exeCandidates = @('D:\Stream To Speaker\stream-to-speaker.exe',
         "$env:ProgramFiles\Stream To Speaker\stream-to-speaker.exe",
         'C:\Program Files\Stream To Speaker\stream-to-speaker.exe')
# 按你的设备改扬声器名称。
$playerArgs = @('--startup','--player','Airplay-r1','--no-discovery','--no-sendspin')
# 仅作回退：R1 地址与 RAOP 端口通常从程序日志解析。把 192.0.2.20 换成你的 R1 地址。
$defaultR1Ip = '192.0.2.20'
$defaultRaopPort = 52244
$intervalSeconds = 6
$requiredFails = 1
$stuckChecksBeforeAction = 2
$recoverCooldownSeconds = 60
$wakeCooldownSeconds = 20
$maxWakeAttempts = 2
$logFile = Join-Path $env:LOCALAPPDATA 'StreamToSpeaker\watchdog.log'
$appLogPath = Join-Path $env:LOCALAPPDATA 'StreamToSpeaker\stream-to-speaker.log'
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$audioSetter = Join-Path $scriptDir 'set-default-audio.py'
# Stream To Speaker 安装的虚拟扬声器名称，启动时按名称探测其 GUID；
# 若你的端点名称不同，可直接填 $streamEndpointGuid。
$streamEndpointName = 'Stream To Speaker'
$streamEndpointGuid = ''
# mediacenter 入口：AirPlayService 未导出（shell 直接 startservice 会报
# "Requires permission not exported from uid 10009"），用该 Activity 才能重新
# 绑定 AirPlay/DLNA/daemon 全部服务。
$receiverActivity = 'com.droidlogic.mediacenter/.MediaCenterActivity'

function Watchdog-Log([string]$text) {
    try {
        $line = '{0} {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $text
        Add-Content -LiteralPath $logFile -Value $line -ErrorAction SilentlyContinue
    } catch {}
}

function Resolve-Tool([string[]]$names, [string[]]$fallbacks) {
    foreach ($n in $names) {
        try {
            $c = Get-Command $n -ErrorAction SilentlyContinue
            if ($c) { return $c.Source }
        } catch {}
    }
    foreach ($f in $fallbacks) {
        if ($f -and (Test-Path -LiteralPath $f)) { return $f }
    }
    return $null
}

$exe = $exeCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $exe) {
    Watchdog-Log 'stream-to-speaker.exe not found in known install paths - exiting'
    exit 1
}

$adbExe = Resolve-Tool @('adb.exe','adb') @(
    "$env:LOCALAPPDATA\Microsoft\WinGet\Packages\Google.PlatformTools_Microsoft.Winget.Source_8wekyb3d8bbwe\platform-tools\adb.exe",
    'C:\Program Files\platform-tools\adb.exe')
$pythonExe = Resolve-Tool @('python.exe','python','py.exe') @(
    "$env:LOCALAPPDATA\Programs\Python\Python312\python.exe")

if ($adbExe) { Watchdog-Log ("adb: {0}" -f $adbExe) } else { Watchdog-Log 'adb NOT found - R1 receiver recovery disabled' }
if ($pythonExe) { Watchdog-Log ("python: {0}" -f $pythonExe) } else { Watchdog-Log 'python NOT found - output control disabled' }

# 启动时按名称探测一次 Stream 端点 GUID（不硬编码）。
if ($pythonExe -and (Test-Path -LiteralPath $audioSetter)) {
    try {
        $found = & $pythonExe $audioSetter ("--find={0}" -f $streamEndpointName) 2>&1
        if ($found) {
            $candidate = ($found | Select-Object -Last 1).ToString().Trim().Trim('{}').ToLower()
            if ($candidate) { $streamEndpointGuid = $candidate }
        }
    } catch {}
}
if ($streamEndpointGuid) {
    Watchdog-Log ("stream endpoint: {0}" -f $streamEndpointGuid)
} else {
    Watchdog-Log ("could not detect the '{0}' endpoint - output detection disabled" -f $streamEndpointName)
}

# 直接读取 Windows 当前默认渲染端点（不依赖可能过期的程序日志）。
function Get-CurrentOutputGuid {
    if (-not $pythonExe -or -not (Test-Path -LiteralPath $audioSetter)) { return $null }
    try {
        $out = & $pythonExe $audioSetter --get 2>&1
        if ($out) { return ($out | Select-Object -Last 1).ToString().Trim().Trim('{}').ToLower() }
    } catch {}
    return $null
}

# 从程序日志解析最近一次会话的 R1 地址与 RTSP 端口，不写死。
function Get-SessionEndpoint {
    $result = @{ Ip = $defaultR1Ip; Port = $defaultRaopPort }
    try {
        if (Test-Path -LiteralPath $appLogPath) {
            $last = Select-String -LiteralPath $appLogPath -Pattern 'session up .*?([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+):([0-9]+) \(RTSP\)' | Select-Object -Last 1
            if ($last) {
                $result.Ip = $last.Matches[0].Groups[1].Value
                $result.Port = [int]$last.Matches[0].Groups[2].Value
            }
        }
    } catch {}
    return $result
}

# 纯 TCP 可达性探测。只在没有会话时调用，不会干扰正在播放的 AirPlay 流。
function Test-TcpPort([string]$ip, [int]$port, [int]$timeoutMs = 1500) {
    try {
        $client = New-Object System.Net.Sockets.TcpClient
        $async = $client.BeginConnect($ip, $port, $null, $null)
        $ok = $async.AsyncWaitHandle.WaitOne($timeoutMs, $false) -and $client.Connected
        $client.Close()
        return [bool]$ok
    } catch { return $false }
}

# 通过无线 ADB 重新拉起 R1 接收端。
function Restore-R1Receiver([string]$ip) {
    if (-not $adbExe) { Watchdog-Log 'cannot recover R1 receiver: adb missing'; return $false }
    try {
        & $adbExe connect ("{0}:5555" -f $ip) 2>&1 | Out-Null
        $out = & $adbExe -s ("{0}:5555" -f $ip) shell am start -n $receiverActivity 2>&1
        Watchdog-Log ("R1 receiver recovery issued via adb: {0}" -f (($out -join ' ') -replace '\s+',' ').Trim())
        return $true
    } catch {
        Watchdog-Log ("R1 receiver recovery failed: " + $_.Exception.Message)
        return $false
    }
}

# 把默认输出切离再切回，用于唤醒 Stream To Speaker（见背景第 3 条）。
function Wake-App {
    if (-not $pythonExe -or -not (Test-Path -LiteralPath $audioSetter)) {
        Watchdog-Log 'cannot wake app: python or set-default-audio.py missing'
        return $false
    }
    try {
        $out = & $pythonExe $audioSetter --wake 2>&1
        Watchdog-Log ("wake via output toggle: " + (($out -join ' ') -replace '\s+',' ').Trim())
        return $true
    } catch {
        Watchdog-Log ("wake failed: " + $_.Exception.Message)
        return $false
    }
}

function Restart-App([array]$procs, [string]$why) {
    Watchdog-Log ("restarting stream-to-speaker ({0}, procs={1})" -f $why, $procs.Count)
    foreach ($p in $procs) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Seconds 2
    Start-Process -FilePath $exe -ArgumentList $playerArgs
}

Watchdog-Log 'watchdog started (v3: receiver recovery + output-toggle wake)'
$loop = 0
$r1Down = $false
$stuckCount = 0
$wakeAttempts = 0
$lastRecoverAttempt = [datetime]::MinValue
$lastWake = [datetime]::MinValue

while ($true) {
    try {
        $loop++
        $ep = Get-SessionEndpoint
        $conn = Get-NetTCPConnection -RemoteAddress $ep.Ip -RemotePort $ep.Port -State Established -ErrorAction SilentlyContinue
        $procs = @(Get-Process stream-to-speaker -ErrorAction SilentlyContinue)
        # 主进程：命令行不含 --watch（watcher 残骸带该参数）
        $mainProcs = @()
        if ($procs.Count -gt 0) {
            $mainProcs = @(Get-CimInstance Win32_Process -Filter "Name='stream-to-speaker.exe'" |
                Where-Object { $_.CommandLine -notmatch '--watch' })
        }

        if ($conn) {
            if ($r1Down) { Watchdog-Log 'R1 receiver reachable again and session restored'; $r1Down = $false }
            if ($stuckCount -ne 0 -or $wakeAttempts -ne 0) {
                Watchdog-Log ("session healthy (loop {0})" -f $loop)
                $stuckCount = 0
                $wakeAttempts = 0
            }
        }
        else {
            # 无会话：先探测接收端，再判断责任在哪一侧。
            $reachable = Test-TcpPort $ep.Ip $ep.Port
            $currentGuid = Get-CurrentOutputGuid
            $outputIsR1 = ($streamEndpointGuid -and $currentGuid -eq $streamEndpointGuid)

            if (-not $reachable) {
                # R1 侧故障（接收端进程崩溃，RAOP 端口消失）。
                if (-not $r1Down) {
                    Watchdog-Log ("R1 RTSP {0}:{1} unreachable - receiver down, treating as R1 fault" -f $ep.Ip, $ep.Port)
                    $r1Down = $true
                }
                if (((Get-Date) - $lastRecoverAttempt).TotalSeconds -ge $recoverCooldownSeconds) {
                    Watchdog-Log 'recovering R1 receiver via adb'
                    Restore-R1Receiver $ep.Ip | Out-Null
                    $lastRecoverAttempt = Get-Date
                }
                $stuckCount = 0
            }
            elseif ($r1Down) {
                # 接收端已恢复。程序不会自己重试，且必须见到输出变化才连接，
                # 因此重启程序并唤醒。
                Watchdog-Log 'R1 receiver back - restarting app and waking it'
                Restart-App $procs 'after R1 recovery'
                $r1Down = $false
                $stuckCount = 0
                $wakeAttempts = 0
                $lastRecoverAttempt = Get-Date
                Start-Sleep -Seconds 8
            }
            elseif ($mainProcs.Count -gt 0 -and -not $outputIsR1) {
                # 接收端正常，用户把声音切到了别处：让路，不抢。
                $stuckCount = 0
            }
            elseif ($mainProcs.Count -eq 0) {
                # 程序已死（或只剩 watcher 残骸）。
                $stuckCount++
                if ($stuckCount -ge $requiredFails) {
                    Restart-App $procs 'app not running'
                    $stuckCount = 0
                    $wakeAttempts = 0
                    $lastWake = Get-Date
                    Start-Sleep -Seconds 8
                    continue
                }
            }
            else {
                # 程序存活、输出在 R1、接收端可达，却无会话：多半卡在 "connecting"。
                $stuckCount++
                if ($stuckCount -ge $stuckChecksBeforeAction -and
                    ((Get-Date) - $lastWake).TotalSeconds -ge $wakeCooldownSeconds) {
                    if ($wakeAttempts -lt $maxWakeAttempts) {
                        Watchdog-Log ("no session while output is on R1 - waking app (attempt {0}/{1})" -f ($wakeAttempts + 1), $maxWakeAttempts)
                        Wake-App | Out-Null
                        $wakeAttempts++
                    }
                    else {
                        Watchdog-Log 'wake attempts exhausted - restarting app'
                        Restart-App $procs 'wake attempts exhausted'
                        $wakeAttempts = 0
                    }
                    $lastWake = Get-Date
                    $stuckCount = 0
                }
            }
        }
    } catch {
        Watchdog-Log ("loop error: " + $_.Exception.Message)
    }
    Start-Sleep -Seconds $intervalSeconds
}
