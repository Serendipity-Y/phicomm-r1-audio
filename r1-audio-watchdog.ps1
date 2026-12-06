[CmdletBinding()]
param(
    # 角色：Primary（主力机，默认）或 Secondary（副机：用户不在 R1 时彻底静默，绝不开机抢连或动 R1 接收端）
    [ValidateSet('Primary', 'Secondary')]
    [string]$Role = 'Primary'
)

# R1 音频看门狗 v9 —— 持续守护 Windows -> R1 AirPlay、底灯多色呼吸，并彻底根治多机互抢
#
# v9（2026-12-06）：
# - 新增显式主/副机角色参数（-Role Primary | Secondary，默认 Primary 向后兼容）：
#   Secondary（副机）模式下，只要本机用户当前不在 R1（且无待拉回的自身故障回退），看门狗
#   完全静默——不重启未运行的 Stream、不探测/重启 R1 接收端、不发 ADB，从根上杜绝副机
#   登录或程序崩溃时抢断主力机。只有通过 r1-takeover.ps1 或手动切到 R1 后才介入守护。
# - 修复「程序已死重启分支漏掉礼让检查」：即便是 Primary 主力机，在用户用耳机且程序死亡
#   需要重启前、以及故障回退拉回前，也全部经过统一的多机占用门禁 Test-SafeToTouchR1。
# - 修复「接收端恢复分支在礼让前执行」：需连续 2 轮端口不可达且经只读 /proc/net/tcp6
#   确认 52244 无其他设备占用后才拉起 mediacenter，防止 Wi-Fi 瞬时抖动误动主力机会话。
# - 修复「ADB 查询失败被误判为空闲」：Get-R1PeerStatus 改为带 PROBE_OK 哨兵的四态返回
#   （Occupied / Free / Unknown / Disabled）。ADB 超时、离线或被他机占用返回 Unknown 时
#   采取保守礼让（fail-closed），未装 adb 时返回 Disabled 不影响纯单机用户。
#
# v8（2026-12-06）：
# - 多设备防互抢（双 Windows / 手机混用）：读取 R1 内核 /proc/net/tcp6 中 RAOP 端口当前
#   ESTABLISHED 对端 IP，被其他设备占用时礼让静默并断开临时 ADB。
# - 防流量波动卡顿配合：自动把 stream-to-speaker 主进程设为 High CPU 优先级。
#
# v7（2026-12-06）：
# - 增加底灯自动复活联动（$enableAmbientLight = $true）：R1 重启后自动补推并拉起底灯
#   守护（默认带 10 分钟无播放自动熄灯、复播 3 秒重亮策略），尊重 sleeping 与 manual-off。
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
# 连续多少次 TCP 端口不可达才触发 R1 接收端恢复，过滤单次 Wi-Fi 抖动。
$unreachableChecksBeforeRecover = 2
$isSecondary = ($Role -eq 'Secondary')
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

# 带「离线自动重连」的无线 ADB shell 调用：当两台电脑共用一台 R1 的无线 ADB 时，
# 另一台电脑连过之后本机 adbd 缓存容易卡在 offline 状态（单跑 adb connect 清不掉，
# 必须先 disconnect 再 connect）。
function Invoke-AdbShellWithRetry([string]$target, [string]$quotedShellCmd, [int]$timeoutMs = 5000) {
    $null = Invoke-Adb @('connect', $target) 4000
    $out = Invoke-Adb @('-s', $target, 'shell', $quotedShellCmd) $timeoutMs
    if ($out -match 'device offline|error: closed|device not found|protocol fault|cannot connect') {
        $null = Invoke-Adb @('disconnect', $target) 2000
        $null = Invoke-Adb @('connect', $target) 4000
        $out = Invoke-Adb @('-s', $target, 'shell', $quotedShellCmd) $timeoutMs
    }
    return $out
}

# 通过无线 ADB 重新拉起 R1 接收端。
function Restore-R1Receiver([string]$ip) {
    if (-not $adbExe) { Watchdog-Log 'cannot recover R1 receiver: adb missing'; return $false }
    $target = '{0}:5555' -f $ip
    $start = Invoke-AdbShellWithRetry $target ('"am start -n ' + $receiverActivity + '"') 15000
    Watchdog-Log ("R1 receiver recovery issued via adb: {0}" -f ($start -replace '\s+', ' '))
    return $true
}

# 检查并复活 R1 底灯多色呼吸守护（仅在会话健康且未手动关灯时触发）。
function Ensure-R1AmbientLight([string]$ip) {
    if (-not $enableAmbientLight -or -not $adbExe) { return }
    if (-not (Test-Path -LiteralPath $lightScriptLocal)) { return }
    $target = '{0}:5555' -f $ip
    $statusCmd = '"/system/bin/sh /data/local/tmp/r1-color-breathe.sh status 2>/dev/null || echo LIGHT_MISSING"'
    $status = Invoke-AdbShellWithRetry $target $statusCmd 5000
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

# 查询 R1 当前 RAOP 端口的占用状态（带 PROBE_OK 哨兵的四态返回，绝不把查询失败当成空闲）：
# - Occupied : 已被局域网内另一台设备（非本机 IP）ESTABLISHED 占用
# - Free     : 查询成功且无其他设备占用（空闲，或仅有本机刚崩的残骸连接）
# - Unknown  : ADB 超时 / 离线 / 被另一台电脑抢占等查询失败（保守礼让，不盲目抢连）
# - Disabled : 本机未安装 adb（纯单机无 ADB 场景不阻断原有自愈）
function Get-R1PeerStatus([string]$r1Ip, [int]$port) {
    if (-not $adbExe) {
        return @{ State = 'Disabled'; Peer = ''; Detail = 'adb missing' }
    }
    $target = '{0}:5555' -f $r1Ip
    $portHex = '{0:X4}' -f $port
    $cmd = '"cat /proc/net/tcp /proc/net/tcp6 2>/dev/null | grep -i :' + $portHex + '; echo PROBE_OK"'
    $out = Invoke-AdbShellWithRetry $target $cmd 4000
    if (-not $out -or ($out -notmatch 'PROBE_OK') -or ($out -match 'timed out|offline|device not found|cannot connect|failed:|error:')) {
        $reason = if ($out) { ($out -replace '\s+', ' ').Trim() } else { 'empty response' }
        return @{ State = 'Unknown'; Peer = ''; Detail = $reason }
    }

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
        return @{ State = 'Occupied'; Peer = $otherPeer; Detail = "occupied by $otherPeer" }
    }
    return @{ State = 'Free'; Peer = ''; Detail = 'no other peer' }
}

# 统一的多机礼让门禁：在执行任何可能影响 R1 的动作（重启 Stream、唤醒、拉回输出、重启接收端）
# 之前必须通过此检查。返回 $true 表示可安全动作，$false 表示必须礼让静默。
function Test-SafeToTouchR1([string]$r1Ip, [int]$port, [string]$actionLabel, [bool]$forceFresh = $false) {
    $isStandingDown = ([bool]$script:occupiedByPeer) -or $script:peerUnknown
    $needProbe = $forceFresh -or (-not $isStandingDown) -or
        (((Get-Date) - $script:lastOccupiedCheck).TotalSeconds -ge $occupiedCheckIntervalSeconds)

    if ($needProbe) {
        $script:lastOccupiedCheck = Get-Date
        $st = Get-R1PeerStatus $r1Ip $port
        switch ($st.State) {
            'Occupied' {
                if ($script:occupiedByPeer -ne $st.Peer) {
                    Watchdog-Log ("R1 is in use by {0} - standing down ({1})" -f $st.Peer, $actionLabel)
                    $script:occupiedByPeer = $st.Peer
                }
                $script:peerUnknown = $false
                return $false
            }
            'Unknown' {
                if (-not $script:peerUnknown) {
                    Watchdog-Log ("cannot verify R1 occupancy via adb ({0}) - standing down conservatively ({1})" -f $st.Detail, $actionLabel)
                    $script:peerUnknown = $true
                }
                $script:occupiedByPeer = ''
                return $false
            }
            default {
                if ($script:occupiedByPeer) {
                    Watchdog-Log ("R1 released by {0} - resuming normal watch" -f $script:occupiedByPeer)
                    $script:occupiedByPeer = ''
                }
                if ($script:peerUnknown) {
                    Watchdog-Log 'R1 occupancy check recovered (free) - resuming normal watch'
                    $script:peerUnknown = $false
                }
                return $true
            }
        }
    }
    return (-not $isStandingDown)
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
$unreachableChecks = 0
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
$peerUnknown = $false
$lastOccupiedCheck = [datetime]::MinValue
$lastRecoverAttempt = [datetime]::MinValue
$lastWake = [datetime]::MinValue
$lastRestart = [datetime]::MinValue
$lastEndpointCheck = [datetime]::MinValue
$lastLightCheck = [datetime]::MinValue

Watchdog-Log ("watchdog started (v9: role={0}; fail-closed peer yield; high-prio={1}; ambient light guard={2}, idle={3}s)" -f
    $Role, $elevateStreamPriority, $enableAmbientLight, $lightIdleTimeoutSeconds)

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
            $unreachableChecks = 0
            if ($occupiedByPeer) { $occupiedByPeer = '' }
            if ($peerUnknown) { $peerUnknown = $false }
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

        # 无会话：先读取本机 Windows 当前默认输出（纯本机 COM，零网络/ADB 开销）。
        # Stream 端点 GUID 定期重新探测（驱动重装后会变）。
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
        if (-not $streamEndpointGuid) { Start-Sleep -Seconds $intervalSeconds; continue }
        $roles = Get-OutputRoles
        if (-not $roles.ContainsKey(0) -or -not $roles.ContainsKey(1)) {
            if (-not $warnedUnknown) {
                Watchdog-Log 'cannot read the current output - staying silent to avoid stealing it'
                $warnedUnknown = $true
            }
            Start-Sleep -Seconds $intervalSeconds
            continue
        }
        $warnedUnknown = $false
        $userOnR1 = Test-UserOnR1 $roles

        # 副机硬边界（Secondary 模式）：只要用户当前不在 R1 且没有待处理的自身故障回退，
        # 彻底静默——不重启未运行的 Stream、不探测/重启 R1 接收端、不碰无线 ADB，杜绝抢连主力机。
        if ($isSecondary -and (-not $userOnR1) -and (-not ($fallback -and $userWantsR1))) {
            $phase = ''
            $noSessionChecks = 0
            $unreachableChecks = 0
            $r1Down = $false
            if ($fallback) { $fallback = $null }
            $userWantsR1 = $false
            if ($occupiedByPeer) { $occupiedByPeer = '' }
            if ($peerUnknown) { $peerUnknown = $false }
            Start-Sleep -Seconds $intervalSeconds
            continue
        }

        # 探测 R1 RTSP 端口可达性。需连续失败达到阈值且经多机礼让门禁确认无人占用后，
        # 才通过 ADB 拉起接收端，防止单次 Wi-Fi 抖动误伤另一台正在播放的电脑。
        $reachable = Test-TcpPort $ep.Ip $ep.Port
        if (-not $reachable) {
            $unreachableChecks++
            if ($unreachableChecks -ge $unreachableChecksBeforeRecover) {
                if (-not $r1Down) {
                    Watchdog-Log ("R1 RTSP {0}:{1} unreachable ({2} checks) - verifying before recovery" -f $ep.Ip, $ep.Port, $unreachableChecks)
                    $r1Down = $true
                }
                if (((Get-Date) - $lastRecoverAttempt).TotalSeconds -ge $recoverCooldownSeconds) {
                    if (Test-SafeToTouchR1 $ep.Ip $ep.Port 'receiver recovery' $true) {
                        Watchdog-Log 'recovering R1 receiver via adb'
                        Restore-R1Receiver $ep.Ip | Out-Null
                    }
                    $lastRecoverAttempt = Get-Date
                }
            }
            $phase = ''
            $noSessionChecks = 0
            Start-Sleep -Seconds $intervalSeconds
            continue
        }
        $unreachableChecks = 0
        if ($r1Down) { $r1Down = $false }

        if (-not $userOnR1) {
            # 用户在耳机或别的设备上：不 wake、不动输出。
            $phase = ''
            $noSessionChecks = 0
            if ($fallback) {
                # 程序把声音挪走了。先检查本地条件，再经多机礼让门禁确认 R1 未被他人接管才拉回。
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
                    if (-not (Test-SafeToTouchR1 $ep.Ip $ep.Port 'fallback pullback' $true)) {
                        $fallback = $null
                    }
                    else {
                        # 输出离开 R1 后程序不再自己发起握手，必须由这里切回去。
                        $roleArgs = @()
                        if (-not $fallback.Comms) { $roleArgs = @('--roles=0,1') }
                        $out = & $pythonExe $audioSetter $streamEndpointGuid @roleArgs 2>&1
                        Watchdog-Log ("receiver is back - putting the output back on R1 (the app had moved it to {0}): {1}" -f
                            $fallback.Device, (($out -join ' ') -replace '\s+', ' ').Trim())
                        $fallback = $null
                    }
                }
            }
            if (-not $fallback) { $userWantsR1 = $false }
            if ($mainProcs.Count -eq 0 -and
                ((Get-Date) - $lastRestart).TotalSeconds -ge $restartCooldownSeconds) {
                # 即便是主力机，拉起死掉的 Stream 前也必须确认 R1 未被另一台设备占用，
                # 防止 Stream 带 --player 启动瞬间抢断正在用 R1 的副机或手机。
                if (Test-SafeToTouchR1 $ep.Ip $ep.Port 'dead app restart' $true) {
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
            }
            Start-Sleep -Seconds $intervalSeconds
            continue
        }
        if ($fallback) { $fallback = $null }

        # 用户在 R1：先过多机礼让门禁，确认 R1 未被其他设备占用且 ADB 查询正常才执行自愈。
        if (-not (Test-SafeToTouchR1 $ep.Ip $ep.Port 'session recovery' $false)) {
            $phase = ''
            $noSessionChecks = 0
            Start-Sleep -Seconds $intervalSeconds
            continue
        }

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
