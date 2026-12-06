<#
.SYNOPSIS
Controls the bottom RGB lights on a Phicomm R1 with stock firmware 3448.
.DESCRIPTION
Supports stock steady/breathing presets and a multi-color breathing loop with automatic
idle shutoff (default: turns LEDs off after 600s of no playback, wakes automatically when
playback resumes from any AirPlay/DLNA sender).
.EXAMPLE
.\r1-light-control.ps1 -Target 192.0.2.20:5555 -Mode Rainbow
.EXAMPLE
.\r1-light-control.ps1 -Target 192.0.2.20:5555 -Mode Rainbow -IdleTimeoutSeconds 0
.EXAMPLE
.\r1-light-control.ps1 -Target 192.0.2.20:5555 -Mode RainbowStatus
.EXAMPLE
.\r1-light-control.ps1 -Target 192.0.2.20:5555 -Mode Off
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9.-]*:[0-9]{1,5}$')]
    [string]$Target,

    [Parameter(Mandatory)]
    [ValidateSet('Steady', 'Breathe', 'Rainbow', 'RainbowStatus', 'Off', 'Test')]
    [string]$Mode,

    [ValidateRange(3, 60)]
    [int]$Seconds = 15,

    # Idle shutoff timeout in seconds for Rainbow mode (0 disables idle shutoff).
    [ValidateRange(0, 86400)]
    [int]$IdleTimeoutSeconds = 600,

    # Minimum wlan0 RX rate (KB/s) counted as active playback (AirPlay audio ~30-125 KB/s, silence ~2-4 KB/s).
    [ValidateRange(1, 500)]
    [int]$IdleThresholdKBps = 12
)

$ErrorActionPreference = 'Stop'
$adb = (Get-Command adb.exe -CommandType Application).Source
$connectedDevices = @(& $adb devices)
if ($LASTEXITCODE -ne 0) {
    throw 'Could not list ADB devices.'
}

$onlineTarget = '^' + [regex]::Escape($Target) + '\s+device\s*$'
if (-not ($connectedDevices -match $onlineTarget)) {
    & $adb disconnect $Target | Out-Null
    & $adb connect $Target
}

$identity = @(& $adb -s $Target shell 'getprop ro.product.device; getprop ro.build.version.incremental' |
    Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
if ($LASTEXITCODE -ne 0 -or ($identity -join ' ') -ne 'rk322x_echo 3448') {
    throw 'Expected an online Phicomm R1 with firmware 3448. Check the address and wireless ADB.'
}

$lightTool = '/system/bin/lights_test'
$clearLights = "$lightTool close 203 && $lightTool set 7fff 000000"
$showRed = "$lightTool set 7fff 900000"
$showSteady = "$lightTool show 251"
$showBreathe = "$lightTool show 203"
$remoteLoop = '/data/local/tmp/r1-color-breathe.sh'
$manualOffFlag = '/data/local/tmp/r1-color-breathe.manual_off'
$stopLoop = "if [ -f '$remoteLoop' ]; then /system/bin/sh '$remoteLoop' stop; fi"

$stagedLocal = $null
try {
$command = switch ($Mode) {
    'Steady'  { "touch '$manualOffFlag' && $stopLoop && $clearLights && $showSteady" }
    'Breathe' { "touch '$manualOffFlag' && $stopLoop && $clearLights && $showBreathe" }
    'Off'     { "touch '$manualOffFlag' && $stopLoop && $clearLights" }
    'Rainbow' {
        $source = Join-Path $PSScriptRoot 'r1-color-breathe.sh'
        $shellText = [IO.File]::ReadAllText($source) -replace '\r\n', [string][char]10
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        $stagedLocal = Join-Path ([IO.Path]::GetTempPath()) ("r1-color-breathe-" + [guid]::NewGuid().ToString('N') + ".sh")
        [IO.File]::WriteAllText($stagedLocal, $shellText, $utf8NoBom)
        $stagedRemote = "$remoteLoop.$([guid]::NewGuid().ToString('N'))"
        & $adb -s $Target push $stagedLocal $stagedRemote | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw 'Failed to push r1-color-breathe.sh to R1.'
        }
        "$stopLoop && chmod 700 '$stagedRemote' && mv '$stagedRemote' '$remoteLoop' && /system/bin/sh '$remoteLoop' start $IdleTimeoutSeconds $IdleThresholdKBps"
    }
    'RainbowStatus' {
        "if [ -f '$remoteLoop' ]; then /system/bin/sh '$remoteLoop' status; elif [ -f '$manualOffFlag' ]; then echo 'Color breathing is stopped (manual-off).'; else echo 'Color breathing is stopped.'; fi"
    }
    'Test'    {
        Write-Host "Watch the bottom RGB lights: red, steady blue, then breathing blue. Each lasts $Seconds seconds."
        $stages = @(
            $stopLoop
            $clearLights
            $showRed
            "sleep $Seconds"
            "$lightTool set 7fff 000000"
            $showSteady
            "sleep $Seconds"
            "$lightTool close 251"
            $showBreathe
            "sleep $Seconds"
            $clearLights
            'trap - EXIT'
        ) -join ' && '
        ("trap '{0}' EXIT; {1}" -f $clearLights, $stages)
    }
}

$result = @(& $adb -s $Target shell "$command && echo R1_LIGHT_DONE")
if ($LASTEXITCODE -ne 0 -or $result -notcontains 'R1_LIGHT_DONE') {
    throw ("R1 did not complete the light command. " + ($result -join ' ').Trim())
}

$result | Where-Object { $_ -and $_ -ne 'R1_LIGHT_DONE' }
Write-Output "R1 light command completed: $Mode"
} finally {
    if ($stagedLocal -and (Test-Path -LiteralPath $stagedLocal)) {
        Remove-Item -LiteralPath $stagedLocal -Force -ErrorAction SilentlyContinue
    }
}
