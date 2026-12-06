<#
.SYNOPSIS
Cleanly takes over a shared Phicomm R1 AirPlay speaker on the current Windows PC.
.DESCRIPTION
Designed for LANs with multiple Windows PCs (or phones) sharing one Phicomm R1:
1. Checks whether this PC already holds the AirPlay session.
2. Checks R1's /proc/net/tcp6 via wireless ADB to see if another device currently holds port 52244.
   If occupied by another device, cleanly restarts com.droidlogic.mediacenter so the old session
   is released without waiting out HappyCast's 20-second teardown cooldown.
3. Ensures Stream To Speaker is running on this PC (with High priority), switches Windows playback
   output to Stream To Speaker, triggers an immediate AirPlay handshake, and verifies connection.
Other PCs running r1-audio-watchdog.ps1 v8+ will detect this PC's IP on R1 and automatically stand down.
.EXAMPLE
.\r1-takeover.ps1
.EXAMPLE
.\r1-takeover.ps1 -Target 192.0.2.20:5555 -PlayerName "Airplay-r1"
#>
[CmdletBinding()]
param(
    # Optional R1 wireless ADB target (IP:5555). If omitted, auto-detected from Stream To Speaker log.
    [string]$Target = '',

    # AirPlay speaker name in Stream To Speaker.
    [string]$PlayerName = 'Airplay-r1',

    # Fallback RAOP port when not yet seen in Stream To Speaker log.
    [int]$RaopPort = 52244,

    # Stream To Speaker Windows virtual endpoint keyword.
    [string]$EndpointName = 'Stream To Speaker',

    # Optional: ask Y/N before interrupting another device currently playing on R1.
    # Default is immediate one-click takeover.
    [switch]$ConfirmTakeover
)

$ErrorActionPreference = 'Stop'
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$audioSetter = Join-Path $scriptDir 'set-default-audio.py'
$appLogPath = Join-Path $env:LOCALAPPDATA 'StreamToSpeaker\stream-to-speaker.log'

function Resolve-Tool([string[]]$names, [string[]]$fallbacks) {
    foreach ($n in $names) {
        $c = Get-Command $n -ErrorAction SilentlyContinue
        if ($c) { return $c.Source }
    }
    foreach ($f in $fallbacks) {
        if ($f -and (Test-Path -LiteralPath $f)) { return $f }
    }
    return $null
}

$adbExe = Resolve-Tool @('adb.exe', 'adb') @(
    "$env:LOCALAPPDATA\Microsoft\WinGet\Packages\Google.PlatformTools_Microsoft.Winget.Source_8wekyb3d8bbwe\platform-tools\adb.exe",
    'C:\Program Files\platform-tools\adb.exe')
$pythonExe = Resolve-Tool @('python.exe', 'python', 'py.exe') @(
    "$env:LOCALAPPDATA\Programs\Python\Python312\python.exe")
$streamExe = @(
    'D:\Stream To Speaker\stream-to-speaker.exe',
    "$env:ProgramFiles\Stream To Speaker\stream-to-speaker.exe",
    'C:\Program Files\Stream To Speaker\stream-to-speaker.exe'
) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1

if (-not $streamExe) { throw 'stream-to-speaker.exe not found.' }
if (-not $pythonExe -or -not (Test-Path -LiteralPath $audioSetter)) {
    throw 'Python 3 and set-default-audio.py (in the same folder) are required.'
}

# Resolve R1 IP and RAOP port from parameter or Stream To Speaker log.
$r1Ip = ''
if ($Target) {
    if ($Target -match '^([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)(?::[0-9]+)?$') {
        $r1Ip = $matches[1]
    } else {
        throw "Invalid -Target format: $Target (expected IP or IP:5555)"
    }
} elseif (Test-Path -LiteralPath $appLogPath) {
    $last = Select-String -LiteralPath $appLogPath -Pattern 'session up .*?([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+):([0-9]+) \(RTSP\)' | Select-Object -Last 1
    if ($last) {
        $r1Ip = $last.Matches[0].Groups[1].Value
        $RaopPort = [int]$last.Matches[0].Groups[2].Value
    }
}
if (-not $r1Ip) {
    throw 'Could not auto-detect R1 IP from Stream To Speaker log. Pass -Target <R1_IP>:5555.'
}
$adbTarget = '{0}:5555' -f $r1Ip

function ConvertFrom-ProcNetHexIp([string]$hexAddr) {
    $h = $hexAddr.Trim().ToUpperInvariant()
    if ($h.Length -eq 32 -and $h.StartsWith('0000000000000000FFFF0000')) { $h = $h.Substring(24, 8) }
    elseif ($h.Length -ne 8) { return '' }
    return '{0}.{1}.{2}.{3}' -f `
        [Convert]::ToInt32($h.Substring(6, 2), 16), `
        [Convert]::ToInt32($h.Substring(4, 2), 16), `
        [Convert]::ToInt32($h.Substring(2, 2), 16), `
        [Convert]::ToInt32($h.Substring(0, 2), 16)
}

function Get-LocalIp([string]$remoteIp) {
    try {
        $r = Find-NetRoute -RemoteIPAddress $remoteIp -ErrorAction SilentlyContinue
        $ip = ($r | Where-Object { $_.IPAddress -and $_.IPAddress -notlike '127.*' } | Select-Object -First 1).IPAddress
        if ($ip) { return $ip }
    } catch {}
    return ''
}

function Test-TcpPort([string]$ip, [int]$port, [int]$timeoutMs = 1000) {
    try {
        $c = New-Object System.Net.Sockets.TcpClient
        $a = $c.BeginConnect($ip, $port, $null, $null)
        $ok = $a.AsyncWaitHandle.WaitOne($timeoutMs, $false) -and $c.Connected
        $c.Close()
        return [bool]$ok
    } catch { return $false }
}

function Invoke-SoftStereoWake {
    # Short -36 dB 44.1 kHz 16-bit stereo WAV wakes Stream To Speaker's on-demand AirPlay handshake
    # without any loud chime (never use mono WAV, which crashes Stream To Speaker 0.2.0).
    $wavPath = Join-Path ([IO.Path]::GetTempPath()) ("r1-takeover-wake-" + [guid]::NewGuid().ToString('N') + ".wav")
    try {
        $pyCode = @"
import math, struct, wave
sr, dur = 44100, 0.9
n = int(sr * dur)
buf = bytearray()
for i in range(n):
    v = int(500 * math.sin(2 * math.pi * 440 * i / sr))
    buf += struct.pack('<hh', v, v)
with wave.open(r'$wavPath', 'wb') as wf:
    wf.setnchannels(2); wf.setsampwidth(2); wf.setframerate(sr); wf.writeframes(buf)
"@
        & $pythonExe -c $pyCode
        if (Test-Path -LiteralPath $wavPath) {
            $sp = New-Object System.Media.SoundPlayer $wavPath
            $sp.PlaySync()
        }
    } catch {} finally {
        if (Test-Path -LiteralPath $wavPath) {
            Remove-Item -LiteralPath $wavPath -Force -ErrorAction SilentlyContinue
        }
    }
}

function Ensure-AdbOnline([string]$target) {
    $devs = @(& $adbExe devices 2>&1)
    $onlineRx = '^' + [regex]::Escape($target) + '\s+device\s*$'
    if (-not ($devs -match $onlineRx)) {
        $null = & $adbExe disconnect $target 2>&1
        $null = & $adbExe connect $target 2>&1
    }
}

$endpointGuid = (& $pythonExe $audioSetter "--find=$EndpointName" 2>&1 | Select-Object -Last 1).ToString().Trim().Trim('{}').ToLower()
if (-not $endpointGuid) {
    throw "Could not find Windows audio endpoint '$EndpointName'."
}

$existingConn = Get-NetTCPConnection -RemoteAddress $r1Ip -RemotePort $RaopPort -State Established -ErrorAction SilentlyContinue
$rolesOut = & $pythonExe $audioSetter --get-all 2>&1
$role0 = ($rolesOut | Where-Object { $_ -match '^0\s+' } | Select-Object -First 1) -replace '^0\s+', ''
$role1 = ($rolesOut | Where-Object { $_ -match '^1\s+' } | Select-Object -First 1) -replace '^1\s+', ''
if ($existingConn -and $role0 -eq $endpointGuid -and $role1 -eq $endpointGuid) {
    Write-Output "This PC already owns R1 ($r1Ip`:$RaopPort) and playback output is on R1."
    exit 0
}

# Step 1: Check R1 occupancy via ADB; if another device owns 52244, cleanly recycle mediacenter.
if ($adbExe) {
    Ensure-AdbOnline $adbTarget
    $portHex = '{0:X4}' -f $RaopPort
    $tcpLines = @(& $adbExe -s $adbTarget shell "cat /proc/net/tcp /proc/net/tcp6 2>/dev/null | grep -i :$portHex" 2>&1)
    $localIp = Get-LocalIp $r1Ip
    $otherPeer = ''
    foreach ($line in $tcpLines) {
        if ($line -match '^\s*\d+:\s+[0-9A-Fa-f]+:' + $portHex + '\s+([0-9A-Fa-f]+):[0-9A-Fa-f]{4}\s+01\b') {
            $peer = ConvertFrom-ProcNetHexIp $matches[1]
            if ($peer -and $peer -ne '0.0.0.0' -and $peer -ne '127.0.0.1' -and $peer -ne $localIp) {
                $otherPeer = $peer
                break
            }
        }
    }
    if ($otherPeer) {
        Write-Host ("[TAKEOVER] R1 is currently playing audio from {0} - switching to this PC..." -f $otherPeer) -ForegroundColor Yellow
        if ($ConfirmTakeover) {
            $ans = Read-Host "Interrupt $otherPeer and take over R1? [y/N]"
            if ($ans -notmatch '^(y|yes)$') {
                Write-Output 'Takeover cancelled.'
                exit 0
            }
        }
        $null = & $adbExe -s $adbTarget shell "am force-stop com.droidlogic.mediacenter && am start -n com.droidlogic.mediacenter/.MediaCenterActivity" 2>&1
        $ready = $false
        for ($i = 0; $i -lt 16; $i++) {
            Start-Sleep -Milliseconds 500
            if (Test-TcpPort $r1Ip $RaopPort 600) { $ready = $true; break }
        }
        if (-not $ready) {
            throw "R1 receiver did not reopen port $RaopPort after restart."
        }
        Write-Output "R1 receiver is ready on $r1Ip`:$RaopPort."
    } elseif (-not (Test-TcpPort $r1Ip $RaopPort 1000)) {
        Write-Output "R1 receiver port $RaopPort unreachable - starting MediaCenterActivity..."
        $null = & $adbExe -s $adbTarget shell "am start -n com.droidlogic.mediacenter/.MediaCenterActivity" 2>&1
        Start-Sleep -Seconds 2
    }
}

# Step 2: Ensure Stream To Speaker is running on this PC (with High priority).
$mainProcs = @(Get-CimInstance Win32_Process -Filter "Name='stream-to-speaker.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -notmatch '--watch' })
if ($mainProcs.Count -eq 0) {
    Get-Process -Name 'stream-to-speaker' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 500
    $playerArgs = @('--startup', '--player', $PlayerName, '--no-discovery', '--no-sendspin')
    Start-Process -FilePath $streamExe -ArgumentList $playerArgs
    Write-Output "Started Stream To Speaker..."
    Start-Sleep -Seconds 3
}
Get-Process -Name 'stream-to-speaker' -ErrorAction SilentlyContinue | ForEach-Object {
    try { $_.PriorityClass = 'High' } catch {}
}

# Step 3: Route Windows playback to R1 (or toggle wake if already routed) and nudge on-demand connect.
if ($role0 -eq $endpointGuid -and $role1 -eq $endpointGuid) {
    $null = & $pythonExe $audioSetter --wake 2>&1
} else {
    $null = & $pythonExe $audioSetter $endpointGuid --roles=0,1 2>&1
}
Start-Sleep -Milliseconds 600
if (-not (Get-NetTCPConnection -RemoteAddress $r1Ip -RemotePort $RaopPort -State Established -ErrorAction SilentlyContinue)) {
    Invoke-SoftStereoWake
}

# Step 4: Verify AirPlay session established on this PC.
$connected = $false
for ($i = 0; $i -lt 16; $i++) {
    $conn = Get-NetTCPConnection -RemoteAddress $r1Ip -RemotePort $RaopPort -State Established -ErrorAction SilentlyContinue
    if ($conn) { $connected = $true; break }
    Start-Sleep -Milliseconds 500
}

if ($connected) {
    Write-Output "Takeover succeeded: this PC is now connected to R1 ($r1Ip`:$RaopPort)."
    exit 0
} else {
    Write-Warning "Output is routed to R1, but RTSP session did not establish within 8s. Play any audio or retry in a few seconds."
    exit 1
}
