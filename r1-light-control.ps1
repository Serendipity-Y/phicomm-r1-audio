<#
.SYNOPSIS
Controls the bottom RGB lights on a Phicomm R1 with stock firmware 3448.
.EXAMPLE
.\r1-light-control.ps1 -Target 192.0.2.20:5555 -Mode Breathe
.EXAMPLE
.\r1-light-control.ps1 -Target 192.0.2.20:5555 -Mode Rainbow
.EXAMPLE
.\r1-light-control.ps1 -Target 192.0.2.20:5555 -Mode Test -Seconds 15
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
    [int]$Seconds = 15
)

$ErrorActionPreference = 'Stop'
$adb = (Get-Command adb.exe -CommandType Application).Source
$connectedDevices = @(& $adb devices)
if ($LASTEXITCODE -ne 0) {
    throw 'Could not list ADB devices.'
}

$onlineTarget = '^' + [regex]::Escape($Target) + '\s+device\s*$'
if (-not ($connectedDevices -match $onlineTarget)) {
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
$stopLoop = "if [ -f '$remoteLoop' ]; then /system/bin/sh '$remoteLoop' stop; fi"

$command = switch ($Mode) {
    'Steady'  { "$stopLoop && $clearLights && $showSteady" }
    'Breathe' { "$stopLoop && $clearLights && $showBreathe" }
    'Off'     { "$stopLoop && $clearLights" }
    'Rainbow' {
        $source = Join-Path $PSScriptRoot 'r1-color-breathe.sh'
        $shellText = [IO.File]::ReadAllText($source) -replace '\r\n', [string][char]10
        $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($shellText))
        $stagedLoop = "$remoteLoop.$([guid]::NewGuid().ToString('N'))"
        "umask 077 && echo '$encoded' | busybox base64 -d > '$stagedLoop' && mv '$stagedLoop' '$remoteLoop' && /system/bin/sh '$remoteLoop' start"
    }
    'RainbowStatus' {
        "if [ -f '$remoteLoop' ]; then /system/bin/sh '$remoteLoop' status; else echo 'Color breathing is stopped.'; fi"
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
