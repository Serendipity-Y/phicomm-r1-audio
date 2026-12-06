# R1 音频看门狗 v8 —— 持续守护 Windows -> R1 AirPlay、底灯多色呼吸，并支持多机礼让
#
# v8（2026-12-06）：
# - 多设备防互抢（双 Windows / 手机混用）：本机无会话且准备自愈前，先通过限时 ADB 读取
#   R1 内核 /proc/net/tcp6（及 /proc/net/tcp）中 RAOP 端口当前 ESTABLISHED 的对端 IP。
#   若对端是局域网里的另一台设备（非本机 IP），看门狗立刻礼让静默（不唤醒、不重启、
#   不拉回输出），将复查退避到 15 秒并在查完后主动断开临时 ADB 避免两台电脑抢无线 ADB；
#   等对方断开后自动恢复守护。
# - 防流量波动卡顿配合：自动把 stream-to-speaker 主进程设为 High CPU 优先级（搭配系统
#   DSCP 46 QoS 策略效果最佳）。
#
# v7（2026-12-06）：
# - 增加底灯自动复活联动（$enableAmbientLight = $true）：R1 重启或断电后，设备端
#   /data/local/tmp/r1-color-breathe.sh 进程会消失。看门狗在 AirPlay 会话健康时每
#   60 秒通过限时 ADB 检查一次底灯状态；若进程不在且用户未用 -Mode Off 手动关灯，
#   自动推入并重启底灯守护（默认带 10 分钟无播放自动熄灯、复播 3 秒自动重亮策略）。
# - 处于 10 分钟闲置熄灯待机状态（sleeping）时看门狗不会误判重开，完全尊重休眠策略。
#
# 背景：Stream To Speaker 0.2.0 存在四类问题：
# 1) 静默退出 bug（进程无日志、无崩溃事件直接消失）；
# 2) 切换默认输出（如插耳机）时可能崩溃（0xC0000005 / 0xC0000374），
#    其内置 watcher 崩溃后会记录 "giving up" 并留下带 --watch 的残骸进程；
# 3) 只在「观察到 Windows 默认输出发生变化」时才发起 AirPlay 握手——若启动时
#    输出已经是 Stream 虚拟端点，它会一直卡在 "found ...; connecting" 而不发送
#    RTSP（接收端能看到 TCP 连接建立并分配端口，但收不到 OPTIONS）；
# 4) 启动时必定把 Windows 默认输出指向自己的虚拟端点——因此**重启它会抢走
#    用户当前正在使用的设备**。
#
# v4 修复 v3 会抢走用户耳机的问题（2026-12-04 20:16 实测）：
#   20:16:26 看门狗发现程序不在运行，无条件重启了 Stream
#   20:16:31 Stream 启动把默认输出改成自己的虚拟端点 -> 用户耳机被抢
#   20:16:52 看门狗又执行 wake，再次落在 R1 上
# 两个缺陷：
#   (a) 重启程序时没有检查用户正在用什么设备，也没有在重启后把输出恢复回去；
#   (b) 只读 Multimedia 一个 role 判断用户是否在 R1，而 wake 会改写全部三个
#       role，用户只切换了部分 role 时会被误判为「在用 R1」。
#
# v4 规则：
# - 「用户在 R1」= Console 与 Multimedia 两个 role 都指向 Stream 端点（这两个
#   role 才承载播放音频）。
# - 用户不在 R1 时**完全静默**：不 wake、不重启。唯一例外是程序已死，此时重启
#   程序，并在启动后把 Console/Multimedia 恢复为用户原设备。
# - 读不到输出状态时同样静默——宁可不自愈也不猜，猜测正是抢耳机的原因。
# - R1 接收端恢复始终执行：它只影响 R1 设备，不会改变用户在 Windows 上听到的设备。
#
# v5（2026-12-05）：
# - --wake 只切换 Console/Multimedia 两个 role（改在 set-default-audio.py 里），不再
#   改写 Communications——v4 只修了判定，唤醒仍会把通信设备一起切到 R1。
# - Stream 端点 GUID 每分钟按名称重新探测：驱动晚于看门狗加载、或驱动重装导致 GUID
#   变化时，v4 会一直认为「用户不在 R1」并永久静默。
# - 用户在别的设备上时重启程序：轮询到程序真正接管输出后立即恢复（原来固定等 8 秒），
#   用户听错设备的时间从约 8 秒缩到约 2 秒。
# - 程序已死时的重启在两个分支都遵守 60 秒冷却，程序一启动就崩时不会每 6 秒重启。
# - adb 命令限时执行：R1 断电时 adb connect 会阻塞约 21 秒，会拖住整个循环。
#
# v6（2026-12-05）：
# - 程序连不上 R1 时会把 Windows 默认输出改回别的设备（实测接收端崩溃后声音落到
#   耳机）。v4 把它当成用户自己的选择而永久静默，只能手动切回。v6 认这种回退：
#   程序只记录它自己改默认输出的动作，每条「Windows' output is now {别的设备} for
#   [Console, Multimedia]」都是程序把声音挪走了（连不上、会话中断、程序退出时交还
#   都有）；用户自己切走时，这行之前 0.1 秒内必有一行「giving the sound back」。
#   仅凭日志还不够安全：看门狗必须先见过用户在 R1 上（会话正常，或读到输出在 R1），
#   才会在接收端恢复后把 Console/Multimedia 切回 R1。用户本来就在耳机上时一律不动，
#   即使日志里出现挪走的记录（例如程序启动时把声音交还给耳机）。
# - 「程序活着、输出在 R1、却无会话」时恢复更快：v5 要切换两次（约 60 秒）才重启；
#   v6 切换一次 8 秒内没生效就重启，重启后仍无会话再切换一次。依据是 12-05 10:44
#   那次 124 秒的中断：会话被程序拆除后 +11 秒、+39 秒的切换都无效，重启程序后的
#   切换才生效。该状态无法按需复现，这条流程只能按现有证据设计。
#
# 判定逻辑（每 6 秒一轮）：
# - 存在到 R1 RTSP 端口的已建立 TCP 连接 = 健康，不动作。RTSP 端口与 R1 地址
#   从程序日志的最近一条「session up … (RTSP)」行解析（接收端重启后可能换端口），
#   尚无会话记录时回退到默认值。
# - 无连接 + R1 端口不可达 = R1 接收端故障（com.droidlogic.mediacenter 崩溃后
#   Android 记录 "Service crashed 2 times, stopping" 不再重启它，RAOP 端口永久消失，
#   表现为重连全部 os error 10061）：通过无线 ADB 拉起接收端，20 秒冷却（一次拉起
#   没生效时不必让用户再等一分钟；adb 命令本身有时限）。
# - 无连接 + 端口可达 + 用户不在 R1 = 静默；仅当程序已死才重启并恢复输出。唯一
#   例外是上面说的程序回退：接收端恢复后把 Console/Multimedia 切回 R1。
# - 无连接 + 端口可达 + 用户在 R1 + 程序已死（或只剩 watcher 残骸）：重启程序，
#   启动后仍无会话再切换一次输出。
# - 无连接 + 端口可达 + 用户在 R1 + 程序存活：多半卡在 "connecting"，先切换一次输出
#   （约 2 秒见效），8 秒内没恢复就重启，重启后 8 秒仍无会话再切换一次，然后按
#   60 秒冷却重试。
#
# 可移植性：自动探测 Stream To Speaker 的安装路径（默认位置与 D:\ 均会尝试）；
# R1 地址与 RTSP 端口从日志解析；Stream 虚拟扬声器端点 GUID 按名称自动探测。
# 按你的设备改 $playerArgs 中的扬声器名称即可（见仓库 README）。
#
# 依赖：Windows、PowerShell 5.1+、Python 3（供 set-default-audio.py 使用）、
# platform-tools（adb，用于接收端恢复）。缺少 python 或 adb 时看门狗仍会运行，
# 只是相应能力被禁用并写入日志。**本脚本含中文注释，必须保存为 UTF-8 带 BOM**，
# 否则 PowerShell 5.1 会把中文按 GBK 读取并可能解析失败。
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
# 仅作回退：R1 地址与 RAOP 端口通常从程序日志解析；部署到你的机器时改成你的 R1 地址。
$defaultR1Ip = '192.0.2.20'
$defaultRaopPort = 52244
$intervalSeconds = 6
$stuckChecksBeforeAction = 2
$recoverCooldownSeconds = 20
$wakeCooldownSeconds = 10
$restartCooldownSeconds = 60
# 切换输出或重启程序之后，等这么久仍无会话就判定该动作无效（循环间隔 6 秒，
# 实际在动作后 6~8 秒判定）。
$judgeSeconds = 6
# 程序回退发生后超过这么久就不再切回 R1（期间用户可能已经自己换过设备）。
$fallbackExpireSeconds = 600
$endpointCheckSeconds = 60
# 底灯多色呼吸自动复活：R1 断电/重启后自动重新拉起（附带 10 分钟无播放自动熄灯策略）。
# 不需要底灯联动时把 $enableAmbientLight 改为 $false，或在 R1 上执行 r1-light-control.ps1 -Mode Off。
$enableAmbientLight = $true
$lightIdleTimeoutSeconds = 600
$lightIdleThresholdKBps = 12
$lightCheckIntervalSeconds = 60
# 多设备礼让：检测到 R1 正被局域网另一台电脑或手机占用时的复查间隔（秒）。
$occupiedCheckIntervalSeconds = 15
# 自动将 stream-to-speaker 设为 High 优先级，减轻高负载下音频发包抖动。
$elevateStreamPriority = $true
$logFile = Join-Path $env:LOCALAPPDATA 'StreamToSpeaker\watchdog.log'
$appLogPath = Join-Path $env:LOCALAPPDATA 'StreamToSpeaker\stream-to-speaker.log'
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$audioSetter = Join-Path $scriptDir 'set-default-audio.py'
$lightScriptLocal = Join-Path $scriptDir 'r1-color-breathe.sh'
# Stream To Speaker 安装的虚拟扬声器名称，按名称探测其 GUID。
# 若你的端点名称不同，改 $streamEndpointName。
$streamEndpointName = 'Stream To Speaker'
$streamEndpointGuid = ''
# mediacenter 入口：AirPlayService 未导出（shell 直接 startservice 会报
# "Requires permission not exported from uid 10009"），用该 Activity 才能重新
# 绑定 AirPlay/DLNA/daemon 全部服务。
$receiverActivity = 'com.droidlogic.mediacenter/.MediaCenterActivity'

# 日志文件正被别的程序读取时（例如某个脚本在 tail 它）Add-Content 会写入失败。
# 实测 2026-12-05：Python 以文本模式每 0.3 秒读一次，12 次写入全部失败，而那正是
# 最需要日志的时候。写不进去的行先留在内存里，下次调用时连同新行一起补写，时间戳
# 仍是事件发生时的。
$script:logQueue = New-Object System.Collections.ArrayList
function Watchdog-Log([string]$text) {
    $line = '{0} {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $text
    [void]$script:logQueue.Add($line)
    for ($i = 0; $i -lt 2; $i++) {
        try {
            Add-Content -LiteralPath $logFile -Value $script:logQueue -ErrorAction Stop
            $script:logQueue.Clear()
            return
        } catch {
            Start-Sleep -Milliseconds 50
        }
    }
    if ($script:logQueue.Count -gt 200) { $script:logQueue.RemoveAt(0) }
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
if ($pythonExe) { Watchdog-Log ("python: {0}" -f $pythonExe) } else { Watchdog-Log 'python NOT found - watchdog will stay silent (cannot read output safely)' }

# 按名称探测 Stream 端点 GUID（不硬编码）。探测失败时保留原有值。
function Resolve-StreamEndpoint {
    if (-not $pythonExe -or -not (Test-Path -LiteralPath $audioSetter)) { return $false }
    try {
        $found = & $pythonExe $audioSetter ("--find={0}" -f $streamEndpointName) 2>&1
        $candidate = ($found | Select-Object -Last 1)
        if ($candidate) {
            $candidate = $candidate.ToString().Trim().Trim('{}').ToLower()
            if ($candidate) { $script:streamEndpointGuid = $candidate; return $true }
        }
    } catch {}
    return $false
}

if (Resolve-StreamEndpoint) {
    Watchdog-Log ("stream endpoint: {0}" -f $streamEndpointGuid)
} else {
    Watchdog-Log ("could not detect the '{0}' endpoint - will retry every {1}s and stay silent until then" -f $streamEndpointName, $endpointCheckSeconds)
}

# 当前各 role 的默认端点，直接读 Windows。返回 role->guid 映射；
# 映射不完整表示读不到状态，调用方必须静默。
function Get-OutputRoles {
    $map = @{}
    if (-not $pythonExe -or -not (Test-Path -LiteralPath $audioSetter)) { return $map }
    try {
        $out = & $pythonExe $audioSetter --get-all 2>&1
        foreach ($line in $out) {
            $text = $line.ToString().Trim()
            if ($text -match '^([012])\s+([0-9a-f-]{36})$') {
                $map[[int]$matches[1]] = $matches[2].ToLower()
            }
        }
    } catch {}
    return $map
}

# 只有两个承载播放音频的 role 都指向 Stream 端点，才认为用户在 R1。
function Test-UserOnR1($roles) {
    if (-not $streamEndpointGuid) { return $false }
    if (-not $roles.ContainsKey(0) -or -not $roles.ContainsKey(1)) { return $false }
    return ($roles[0] -eq $streamEndpointGuid) -and ($roles[1] -eq $streamEndpointGuid)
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

# adb 命令限时执行并返回输出。R1 断电时 adb connect 会阻塞约 21 秒，会拖住整个循环。
# 参数里不能含空格（这里只有 IP:端口 和组件名，均无空格）。
function Invoke-Adb([string[]]$arguments, [int]$timeoutMs = 10000) {
    try {
        $info = New-Object System.Diagnostics.ProcessStartInfo
        $info.FileName = $adbExe
        $info.Arguments = ($arguments -join ' ')
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $process = [System.Diagnostics.Process]::Start($info)
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($timeoutMs)) {
            try { $process.Kill() } catch {}
            return 'timed out'
        }
        return ($stdout.Result + ' ' + $stderr.Result).Trim()
    } catch {
        return 'failed: ' + $_.Exception.Message
    }
}

# 程序把声音从 R1 挪到别的设备的最近一条记录，返回 @{ Stamp = 时间; Device = 设备;
# Comms = 是否连 Communications 一起挪了 }，没有则返回 $null。
# 依据（2026-12-05 核对全部 51 条记录）：程序只记录它自己改默认输出的动作；用户自己
# 切走时，这行之前 0.1 秒内必有一行「giving the sound back」，这种情况不算。
function Get-AppFallback {
    if (-not $streamEndpointGuid -or -not (Test-Path -LiteralPath $appLogPath)) { return $null }
    try {
        $giveBackAt = $null
        $found = $null
        $invariant = [Globalization.CultureInfo]::InvariantCulture
        $styles = [Globalization.DateTimeStyles]::AssumeUniversal
        foreach ($line in (Get-Content -LiteralPath $appLogPath -Tail 200 -Encoding UTF8)) {
            if ($line.Length -lt 24) { continue }
            $at = [datetime]::MinValue
            if (-not [datetime]::TryParseExact($line.Substring(1, 23),
                    'yyyy-MM-ddTHH:mm:ss.fff', $invariant, $styles, [ref]$at)) { continue }
            if ($line -match "Windows' output is now \{[0-9a-f.]+\}\.\{([0-9a-f-]{36})\} for \[([^\]]*)\]") {
                $target = $matches[1].ToLower()
                $roleList = $matches[2]
                if ($roleList -eq 'Communications') {
                    if ($found -and $target -eq $found.Device -and ($at - $found.Stamp).TotalSeconds -le 1) {
                        $found.Comms = $true
                    }
                }
                elseif ($target -ne $streamEndpointGuid -and $roleList -match 'Console' -and
                    $roleList -match 'Multimedia' -and
                    -not ($giveBackAt -and ($at - $giveBackAt).TotalSeconds -le 1)) {
                    $found = @{ Stamp = $at; Device = $target; Comms = $false }
                }
            }
            elseif ($line -match 'giving the sound back') { $giveBackAt = $at }
        }
        return $found
    } catch { return $null }
}

# 通过无线 ADB 重新拉起 R1 接收端。
function Restore-R1Receiver([string]$ip) {
    if (-not $adbExe) { Watchdog-Log 'cannot recover R1 receiver: adb missing'; return $false }
    $target = '{0}:5555' -f $ip
    $connect = Invoke-Adb @('connect', $target)
    $start = Invoke-Adb @('-s', $target, 'shell', 'am', 'start', '-n', $receiverActivity) 15000
    Watchdog-Log ("R1 receiver recovery issued via adb: connect: {0} | start: {1}" -f
        ($connect -replace '\s+', ' '), ($start -replace '\s+', ' '))
    return $true
}

# 检查并复活 R1 底灯多色呼吸守护（仅在会话健康且未手动关灯时触发）。
function Ensure-R1AmbientLight([string]$ip) {
    if (-not $enableAmbientLight -or -not $adbExe) { return }
    if (-not (Test-Path -LiteralPath $lightScriptLocal)) { return }
    $target = '{0}:5555' -f $ip
    $null = Invoke-Adb @('connect', $target) 5000
    $statusCmd = '"/system/bin/sh /data/local/tmp/r1-color-breathe.sh status 2>/dev/null || echo LIGHT_MISSING"'
    $status = Invoke-Adb @('-s', $target, 'shell', $statusCmd) 5000
    if ($status -match 'is running|is sleeping|manual-off') { return }
    if ($status -match 'timed out|offline|device not found|cannot connect|failed:|error:') { return }

    # 进程消失（如 R1 刚断电重启）且未手动关灯：推送纯 LF 脚本并重新启动（带闲置熄灯策略）。
    $stagedLocal = $null
    try {
        $shellText = [IO.File]::ReadAllText($lightScriptLocal) -replace '\r\n', [string][char]10
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        $stagedLocal = Join-Path ([IO.Path]::GetTempPath()) ("r1-color-breathe-wd-" + [guid]::NewGuid().ToString('N') + ".sh")
        [IO.File]::WriteAllText($stagedLocal, $shellText, $utf8NoBom)
        $push = Invoke-Adb @('-s', $target, 'push', ('"' + $stagedLocal + '"'), '/data/local/tmp/r1-color-breathe.sh.tmp') 8000
        $startCmd = '"chmod 700 /data/local/tmp/r1-color-breathe.sh.tmp && mv /data/local/tmp/r1-color-breathe.sh.tmp /data/local/tmp/r1-color-breathe.sh && /system/bin/sh /data/local/tmp/r1-color-breathe.sh start ' + $lightIdleTimeoutSeconds + ' ' + $lightIdleThresholdKBps + '"'
        $started = Invoke-Adb @('-s', $target, 'shell', $startCmd) 10000
        Watchdog-Log ("R1 ambient light revived (idle={0}s): push: {1} | start: {2}" -f
            $lightIdleTimeoutSeconds, ($push -replace '\s+', ' '), ($started -replace '\s+', ' '))
    } catch {
        Watchdog-Log ("R1 ambient light revive error: " + $_.Exception.Message)
    } finally {
        if ($stagedLocal -and (Test-Path -LiteralPath $stagedLocal)) {
            Remove-Item -LiteralPath $stagedLocal -Force -ErrorAction SilentlyContinue
        }
    }
}

# 获取本机访问目标 R1 所使用的本地 IPv4 地址，用来区分「别人占用」与「本机刚崩的残骸连接」。
function Get-LocalIpForTarget([string]$remoteIp) {
    try {
        $route = Find-NetRoute -RemoteIPAddress $remoteIp -ErrorAction SilentlyContinue
        if ($route) {
            $ip = ($route | Where-Object { $_.IPAddress -and $_.IPAddress -notlike '127.*' } | Select-Object -First 1).IPAddress
            if ($ip) { return $ip }
        }
    } catch {}
    try {
        $parts = $remoteIp -split '\.'
        if ($parts.Count -eq 4) {
            $prefix = ($parts[0..2] -join '.') + '.'
            $addr = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                Where-Object { $_.IPAddress -like ($prefix + '*') } | Select-Object -First 1
            if ($addr) { return $addr.IPAddress }
        }
    } catch {}
    return ''
}

# 将 /proc/net/tcp(6) 中的小端十六进制 IPv4（8 位或 IPv4-mapped 32 位后 8 位）转为点分十进制。
function ConvertFrom-ProcNetHexIp([string]$hexAddr) {
    if (-not $hexAddr) { return '' }
    $h = $hexAddr.Trim().ToUpperInvariant()
    if ($h.Length -eq 32 -and $h.StartsWith('0000000000000000FFFF0000')) {
        $h = $h.Substring(24, 8)
    }
    elseif ($h.Length -ne 8) {
        return ''
    }
    $b0 = [Convert]::ToInt32($h.Substring(6, 2), 16)
    $b1 = [Convert]::ToInt32($h.Substring(4, 2), 16)
    $b2 = [Convert]::ToInt32($h.Substring(2, 2), 16)
    $b3 = [Convert]::ToInt32($h.Substring(0, 2), 16)
    return '{0}.{1}.{2}.{3}' -f $b0, $b1, $b2, $b3
}

# 查询 R1 当前是否正被局域网内另一台设备（非本机 IP）占用 RAOP 端口。
# 返回对方 IPv4 字符串；空闲或仅本机残骸连接或查不到时返回 ''。
function Get-R1OtherPeer([string]$r1Ip, [int]$port) {
    if (-not $adbExe) { return '' }
    $target = '{0}:5555' -f $r1Ip
    $portHex = '{0:X4}' -f $port
    $null = Invoke-Adb @('connect', $target) 4000
    $cmd = '"cat /proc/net/tcp /proc/net/tcp6 2>/dev/null | grep -i :' + $portHex + '"'
    $out = Invoke-Adb @('-s', $target, 'shell', $cmd) 4000
    if (-not $out -or $out -match 'timed out|offline|device not found|cannot connect|failed:|error:') { return '' }

    $localIp = Get-LocalIpForTarget $r1Ip
    $otherPeer = ''
    foreach ($line in ($out -split "`r?`n")) {
        $t = $line.Trim()
        # 格式：<slot>: <local_hex>:<lport> <rem_hex>:<rport> <state_hex> ...
        if ($t -match '^\d+:\s+[0-9A-Fa-f]+:' + $portHex + '\s+([0-9A-Fa-f]+):[0-9A-Fa-f]{4}\s+01\b') {
            $peerIp = ConvertFrom-ProcNetHexIp $matches[1]
            if ($peerIp -and $peerIp -ne '0.0.0.0' -and $peerIp -ne '127.0.0.1' -and $peerIp -ne $localIp) {
                $otherPeer = $peerIp
                break
            }
        }
    }
    if ($otherPeer) {
        # 确认被其他设备占用时立刻释放本机临时 ADB 连接，避免两台电脑互抢无线 adbd。
        $null = Invoke-Adb @('disconnect', $target) 2000
    }
    return $otherPeer
}

# 将 stream-to-speaker 进程设为 High 优先级，减少网络/CPU 突发时的音频调度抖动。
function Ensure-StreamHighPriority([array]$procs) {
    if (-not $elevateStreamPriority -or -not $procs) { return }
    foreach ($p in $procs) {
        try {
            if ($p.PriorityClass -ne 'High') { $p.PriorityClass = 'High' }
        } catch {}
    }
}

# 把承载播放音频的 role 恢复为用户原先的设备。用于「用户在别的设备上时重启
# 程序」之后——因为 Stream To Speaker 启动会把默认输出指向自己的虚拟端点。
function Restore-Output($roles) {
    if (-not $pythonExe -or -not (Test-Path -LiteralPath $audioSetter)) { return }
    foreach ($role in 0,1) {
        if (-not $roles.ContainsKey($role)) { continue }
        $guid = $roles[$role]
        if (-not $guid -or $guid -eq $streamEndpointGuid) { continue }
        try {
            $out = & $pythonExe $audioSetter $guid ("--roles={0}" -f $role) 2>&1
            Watchdog-Log ("restored role {0} to {1}: {2}" -f $role, $guid, (($out -join ' ') -replace '\s+',' ').Trim())
        } catch {
            Watchdog-Log ("restore role {0} failed: {1}" -f $role, $_.Exception.Message)
        }
    }
}

# 把默认输出的 Console/Multimedia 切离再切回，用于唤醒 Stream To Speaker（见背景第 3 条）。
# 只在用户本来就在 R1 时调用，因此不可能抢走耳机；Communications 角色不动（由
# set-default-audio.py 的 --wake 保证）。
function Wake-App {
    if (-not $pythonExe -or -not (Test-Path -LiteralPath $audioSetter)) { return $false }
    try {
        $out = & $pythonExe $audioSetter --wake 2>&1
        Watchdog-Log ("wake via output toggle: " + (($out -join ' ') -replace '\s+',' ').Trim())
        return $true
    } catch {
        Watchdog-Log ("wake failed: " + $_.Exception.Message)
        return $false
    }
}

# 「程序活着、输出在 R1、接收端可达、却无会话」时的下一步动作，每轮调用一次。
# $phase 是上一步做过的动作：'' 还没动手，'woke' 刚切换过输出，'restarted' 刚重启
# 过程序，'woke-again' 重启后又切换过一次，'waiting' 本轮的办法用尽了，等冷却后
# 从头再来。每个动作之后都要再等一个循环才能判断它有没有生效。
function Step-StuckSession($procs) {
    $script:noSessionChecks++
    # 连续两轮无会话才动手，给程序自己重连（通常 2 秒）留出时间。
    if ($script:noSessionChecks -lt $stuckChecksBeforeAction) { return }
    $phaseAge = ((Get-Date) - $phaseAt).TotalSeconds
    if ($phase -eq 'woke' -or $phase -eq 'woke-again') {
        if ($phaseAge -lt $judgeSeconds) { return }
        $script:phase = 'waiting'
        if ($phase -eq 'woke-again') {
            Watchdog-Log ("still no session after a restart and a toggle - retrying in {0}s" -f $restartCooldownSeconds)
        }
        elseif (((Get-Date) - $lastRestart).TotalSeconds -lt $restartCooldownSeconds) {
            Watchdog-Log 'the toggle did not bring the session back - restart on cooldown'
        }
        else {
            Watchdog-Log 'the toggle did not bring the session back - restarting app'
            Restart-App $procs 'no session after the output toggle'
            $script:phase = 'restarted'
            $script:phaseAt = Get-Date
            $script:lastRestart = Get-Date
            $script:noSessionChecks = 1
        }
        return
    }
    if ($phase -eq 'restarted' -and $phaseAge -lt $judgeSeconds) { return }
    if ($phase -eq 'waiting' -and
        ((Get-Date) - $lastRestart).TotalSeconds -lt $restartCooldownSeconds) { return }
    if (((Get-Date) - $lastWake).TotalSeconds -lt $wakeCooldownSeconds) { return }
    if ($phase -eq 'restarted') {
        Watchdog-Log 'no session after the restart - toggling the output'
        $script:phase = 'woke-again'
    }
    else {
        Watchdog-Log 'no session while user is on R1 - toggling the output'
        $script:phase = 'woke'
    }
    Wake-App | Out-Null
    $script:phaseAt = Get-Date
    $script:lastWake = Get-Date
}

function Restart-App([array]$procs, [string]$why) {
    Watchdog-Log ("restarting stream-to-speaker ({0}, procs={1})" -f $why, $procs.Count)
    foreach ($p in $procs) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Seconds 2
    Start-Process -FilePath $exe -ArgumentList $playerArgs
    Start-Sleep -Milliseconds 500
    Ensure-StreamHighPriority @(Get-Process stream-to-speaker -ErrorAction SilentlyContinue)
}

$loop = 0
$r1Down = $false
$noSessionChecks = 0
# $phase：「程序活着、输出在 R1、却无会话」时上一步做过的动作，用来决定下一步。
$phase = ''
$phaseAt = [datetime]::MinValue
$fallback = $null
$lastFallbackSeen = Get-Date
# $userWantsR1：看门狗见过用户在 R1 上（会话正常，或读到输出在 R1）。只有它为真，
# 回退之后才会把声音拉回 R1——用户本来就在耳机上时一律不动。
$userWantsR1 = $false
$warnedUnknown = $false
$occupiedByPeer = ''
$lastOccupiedCheck = [datetime]::MinValue
$lastRecoverAttempt = [datetime]::MinValue
$lastWake = [datetime]::MinValue
$lastRestart = [datetime]::MinValue
$lastEndpointCheck = [datetime]::MinValue
$lastLightCheck = [datetime]::MinValue

Watchdog-Log ("watchdog started (v8: peer-aware multi-PC yield; high-prio={0}; ambient light guard={1}, idle={2}s)" -f
    $elevateStreamPriority, $enableAmbientLight, $lightIdleTimeoutSeconds)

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

        # 程序是否刚刚因连接失败把声音回退到了别的设备。只认看门狗启动之后的新记录，
        # 否则重启看门狗时会把几小时前的回退当成现状。
        $evidence = Get-AppFallback
        if ($evidence -and $evidence.Stamp -gt $lastFallbackSeen) {
            $lastFallbackSeen = $evidence.Stamp
            $fallback = @{ Device = $evidence.Device; At = Get-Date; Comms = $evidence.Comms }
            Watchdog-Log ("the app moved the output away from R1 to {0}{1}" -f $evidence.Device, $(if ($evidence.Comms) { ' (Communications too)' } else { '' }))
        }

        if ($conn) {
            if ($r1Down) { Watchdog-Log 'R1 receiver reachable again and session restored'; $r1Down = $false }
            if ($occupiedByPeer) { $occupiedByPeer = '' }
            # 会话正常说明程序正把声音送到 R1，即用户在 R1 上。
            $userWantsR1 = $true
            if ($fallback) {
                Watchdog-Log 'session is up - no need to put the output back'
                $fallback = $null
            }
            if ($phase -ne '') {
                Watchdog-Log ("session healthy (loop {0})" -f $loop)
                $phase = ''
            }
            $noSessionChecks = 0
            Ensure-StreamHighPriority $procs
            if ($enableAmbientLight -and ((Get-Date) - $lastLightCheck).TotalSeconds -ge $lightCheckIntervalSeconds) {
                $lastLightCheck = Get-Date
                Ensure-R1AmbientLight $ep.Ip
            }
            continue
        }

        # 无会话：先探测接收端。恢复接收端不会改变用户在 Windows 上听到的设备，
        # 因此始终允许执行。
        $reachable = Test-TcpPort $ep.Ip $ep.Port
        if (-not $reachable) {
            if (-not $r1Down) {
                Watchdog-Log ("R1 RTSP {0}:{1} unreachable - receiver down, recovering" -f $ep.Ip, $ep.Port)
                $r1Down = $true
            }
            if (((Get-Date) - $lastRecoverAttempt).TotalSeconds -ge $recoverCooldownSeconds) {
                Watchdog-Log 'recovering R1 receiver via adb'
                Restore-R1Receiver $ep.Ip | Out-Null
                $lastRecoverAttempt = Get-Date
            }
            $phase = ''
            $noSessionChecks = 0
            continue
        }
        if ($r1Down) { $r1Down = $false }

        # 以下动作都可能改变用户听到的设备，因此必须先确切知道用户当前把音频
        # 路由到哪里。Stream 端点 GUID 定期重新探测（驱动重装后会变）。
        if (((Get-Date) - $lastEndpointCheck).TotalSeconds -ge $endpointCheckSeconds) {
            $lastEndpointCheck = Get-Date
            $previousGuid = $streamEndpointGuid
            if (Resolve-StreamEndpoint) {
                if ($previousGuid -and $previousGuid -ne $streamEndpointGuid) {
                    Watchdog-Log ("stream endpoint changed: {0} -> {1}" -f $previousGuid, $streamEndpointGuid)
                }
            }
            elseif (-not $streamEndpointGuid) {
                Watchdog-Log ("could not detect the '{0}' endpoint - staying silent" -f $streamEndpointName)
            }
        }
        if (-not $streamEndpointGuid) { continue }
        $roles = Get-OutputRoles
        if (-not $roles.ContainsKey(0) -or -not $roles.ContainsKey(1)) {
            if (-not $warnedUnknown) {
                Watchdog-Log 'cannot read the current output - staying silent to avoid stealing it'
                $warnedUnknown = $true
            }
            continue
        }
        $warnedUnknown = $false
        $userOnR1 = Test-UserOnR1 $roles

        # 多设备礼让检查：只要本机打算对 R1 动手（用户在 R1，或准备把程序回退拉回 R1），
        # 先查 R1 当前是否正被局域网另一台电脑或手机占用。若被占用，彻底静默礼让，绝不抢设备。
        if ($userOnR1 -or ($fallback -and $userWantsR1)) {
            $shouldProbePeer = (-not $occupiedByPeer) -or
                (((Get-Date) - $lastOccupiedCheck).TotalSeconds -ge $occupiedCheckIntervalSeconds)
            if ($shouldProbePeer) {
                $lastOccupiedCheck = Get-Date
                $peer = Get-R1OtherPeer $ep.Ip $ep.Port
                if ($peer) {
                    if ($occupiedByPeer -ne $peer) {
                        Watchdog-Log ("R1 is in use by {0} - standing down to avoid conflict" -f $peer)
                        $occupiedByPeer = $peer
                    }
                }
                elseif ($occupiedByPeer) {
                    Watchdog-Log ("R1 released by {0} - resuming normal watch" -f $occupiedByPeer)
                    $occupiedByPeer = ''
                }
            }
            if ($occupiedByPeer) {
                $phase = ''
                $noSessionChecks = 0
                if ($fallback) { $fallback = $null }
                Start-Sleep -Seconds $intervalSeconds
                continue
            }
        }
        elseif ($occupiedByPeer) {
            $occupiedByPeer = ''
        }

        if (-not $userOnR1) {
            # 用户在耳机或别的设备上：不 wake、不动输出。只有程序已死才重启，
            # 并在重启后把输出恢复回去。
            $phase = ''
            $noSessionChecks = 0
            if ($fallback) {
                # 程序把声音挪走了。只有输出还停在它挪到的那台设备上才切回 R1；用户之后
                # 又换过设备、或挪走太久以前，都当作用户已有自己的安排。
                if (($roles[0] -ne $fallback.Device) -or ($roles[1] -ne $fallback.Device)) {
                    Watchdog-Log ("output has moved on to another device (console={0}, multimedia={1}) - leaving it alone" -f $roles[0], $roles[1])
                    $fallback = $null
                }
                elseif (((Get-Date) - $fallback.At).TotalSeconds -ge $fallbackExpireSeconds) {
                    Watchdog-Log 'the app moved the output away too long ago - leaving it alone'
                    $fallback = $null
                }
                elseif (-not $userWantsR1) {
                    # 典型场景：用户在耳机上时程序被重启，启动时它把声音交还给耳机。
                    Watchdog-Log 'the app moved the output, but the user was not on R1 before - leaving it alone'
                    $fallback = $null
                }
                elseif ($mainProcs.Count -gt 0) {
                    # 输出离开 R1 后程序不再自己发起握手，必须由这里切回去。
                    $roleArgs = @()
                    if (-not $fallback.Comms) { $roleArgs = @('--roles=0,1') }
                    $out = & $pythonExe $audioSetter $streamEndpointGuid @roleArgs 2>&1
                    Watchdog-Log ("receiver is back - putting the output back on R1 (the app had moved it to {0}): {1}" -f
                        $fallback.Device, (($out -join ' ') -replace '\s+', ' ').Trim())
                    $fallback = $null
                }
            }
            if (-not $fallback) { $userWantsR1 = $false }
            if ($mainProcs.Count -eq 0 -and
                ((Get-Date) - $lastRestart).TotalSeconds -ge $restartCooldownSeconds) {
                Watchdog-Log ("user is not on R1 (console={0}, multimedia={1}); restarting dead app and restoring output" -f $roles[0], $roles[1])
                Restart-App $procs 'app dead while user is on another device'
                $lastRestart = Get-Date
                # 等到程序真正把输出接管过去再恢复：恢复得太早没有意义，固定等 8 秒
                # 则让用户多听 8 秒错的设备（程序通常约 2 秒完成接管）。
                for ($i = 0; $i -lt 10; $i++) {
                    Start-Sleep -Seconds 1
                    $taken = Get-OutputRoles
                    if ($taken.ContainsKey(0) -and $taken[0] -eq $streamEndpointGuid) { break }
                }
                # 回退未处理时不恢复：重启后的程序会把输出指向 R1 并自己连上，那正是
                # 想要的结果。
                if (-not $fallback) { Restore-Output $roles }
            }
            continue
        }
        if ($fallback) { $fallback = $null }

        # 用户在 R1：这里自愈是安全的。
        $userWantsR1 = $true
        if ($mainProcs.Count -eq 0) {
            if (((Get-Date) - $lastRestart).TotalSeconds -ge $restartCooldownSeconds) {
                Restart-App $procs 'app not running'
                $phase = 'restarted'
                $phaseAt = Get-Date
                $lastRestart = Get-Date
                # 重启后通常能自己连上；下一轮仍无会话就切换一次输出。
                $noSessionChecks = 1
            }
        }
        else {
            Step-StuckSession $procs
        }
    } catch {
        Watchdog-Log ("loop error: " + $_.Exception.Message)
    }
    Start-Sleep -Seconds $intervalSeconds
}
