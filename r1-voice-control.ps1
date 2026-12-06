# 斐讯 R1 语音唤醒的隐藏与恢复（应用层，可随时回退）
#
# 用途：把 R1 当作 Windows 的纯外放时，用 pm hide 隐藏语音包
#       com.phicomm.speaker.device（「小讯小讯」唤醒随之失效），
#       保留原厂 AirPlay/DLNA 接收端继续工作。
#
# 用法（在 Windows 上，adb 已在 PATH，R1 的无线 ADB 已连接地址已知）：
#   .\r1-voice-control.ps1 -Action Verify    # 只读查看包状态
#   .\r1-voice-control.ps1 -Action Hide      # 隐藏语音包（唤醒失效）
#   .\r1-voice-control.ps1 -Action Restore   # 恢复语音包
#   .\r1-voice-control.ps1 -Action Verify -Target 192.0.2.2:5555
#
# 说明：
# - 隐藏状态持久（写入包管理器设置，跨音箱重启保留）。
# - 隐藏后原厂 AirPlay 的新建会话不受影响（实测），但 R1 接收端在旧会话
#   结束后约有 20 秒冷却期：测试重连前先断开旧会话并稍等片刻，
#   不要把冷却期内的 SETUP 拒绝误判为语音包依赖。
# - 该固件（3448）的 pm 包装器损坏，脚本内部用 pm.jar + app_process 变通执行。
# - 本脚本不改分区、不卸载系统包，随时可用 Restore 回退。

param(
    [ValidateSet('Hide','Restore','Verify')][string]$Action = 'Verify',
    [string]$Target = '192.0.2.2:5555'   # 换成你的 R1 的无线 ADB 地址
)

$ErrorActionPreference = 'Stop'
$voice = 'com.phicomm.speaker.device'
$player = 'com.phicomm.speaker.player'
$pm = 'CLASSPATH=/system/framework/pm.jar app_process /system/bin com.android.commands.pm.Pm'

function Get-PackageState($name) {
    $package = @(adb -s $Target shell dumpsys package $name)
    if ($LASTEXITCODE -ne 0) { throw "Could not read $name" }
    $state = $package | Where-Object { $_ -match '^\s*User 0:.*\binstalled=' } | Select-Object -First 1
    if (!$state) { throw "Package state missing for $name" }
    return [pscustomobject]@{
        Name = $name
        State = $state.Trim()
        CodePath = (($package | Where-Object { $_ -match '^\s*codePath=' } | Select-Object -First 1) -replace '^\s*codePath=','')
    }
}

function Set-VoiceHidden($value) {
    $verb = if ($value) {'hide'} else {'unhide'}
    $result = @(adb -s $Target shell "$pm $verb --user 0 $voice")
    $code = $LASTEXITCODE
    $state = Get-PackageState $voice
    if ($code -ne 0 -or ($state.State -notmatch "\bhidden=$($value.ToString().ToLowerInvariant())\b")) {
        throw "Could not verify the updated R1 package state: $($result -join ' ')"
    }
    $result
}

$firmware = (adb -s $Target shell getprop ro.build.version.incremental).Trim()
if ($LASTEXITCODE -ne 0 -or $firmware -ne '3448') { throw 'The connected R1 firmware is different or unavailable.' }
$beforeVoice = Get-PackageState $voice
$beforePlayer = Get-PackageState $player
if ($beforeVoice.CodePath -ne '/system/app/Unisound' -or $beforePlayer.State -notmatch '\binstalled=true hidden=false\b') {
    throw 'The device package layout is different or the player is disabled.'
}
if ($Action -eq 'Hide' -and $beforeVoice.State -match '\bhidden=false\b') {
    [pscustomobject]@{Firmware=$firmware;BeforeVoice=$beforeVoice;BeforePlayer=$beforePlayer;Time=(Get-Date -Format o)} |
        ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $PSScriptRoot 'r1-voice-before.json') -Encoding utf8
    try {
        Set-VoiceHidden $true
        Start-Sleep -Milliseconds 550
        $services = @(adb -s $Target shell dumpsys activity services $player)
        if ($LASTEXITCODE -ne 0 -or ($services -join "`n") -notmatch '\.AirPlayerService\b') {
            throw 'The R1 AirPlay service disappeared.'
        }
        $afterPlayer = Get-PackageState $player
        if ($afterPlayer.State -ne $beforePlayer.State) { throw 'The player package state changed.' }
    } catch {
        $problem = $_
        $current = Get-PackageState $voice
        if ($current.State -match '\bhidden=true\b') { Set-VoiceHidden $false }
        throw $problem
    }
} elseif ($Action -eq 'Restore' -and $beforeVoice.State -match '\bhidden=true\b') {
    Set-VoiceHidden $false
}

Get-PackageState $voice
Get-PackageState $player
adb -s $Target shell ps | Where-Object {$_ -match 'com.phicomm.speaker.device|com.phicomm.speaker.player'} | Select-Object -First 10
