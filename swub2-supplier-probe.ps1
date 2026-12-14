# ============================================================================
#  SWUB2 supplier probe  -  self-contained, no external dependencies
#
#  Purpose: let the vendor reproduce two findings on their own hardware:
#           Scenario A  "target"    does TRIGGER N restore the downstream device?
#           Scenario B  "known bug" does one DATA command break the control port
#                                   and/or push the downstream into Problem 43?
#
#  Usage:
#      powershell -ExecutionPolicy Bypass -File .\swub2-supplier-probe.ps1
#      powershell -ExecutionPolicy Bypass -File .\swub2-supplier-probe.ps1 -ComPort COM5
#      powershell -ExecutionPolicy Bypass -File .\swub2-supplier-probe.ps1 -Scenario A
#
#  Output: console log + swub2-probe-result.json next to this script.
#
#  Requirements: Windows PowerShell 5.1 or later, administrator rights are NOT
#                required for the serial part (PnP queries work as a normal user).
#
#  IMPORTANT: each scenario starts from a freshly re-plugged switch. The script
#             tells you when to re-plug and waits for you to press Enter.
# ============================================================================

param(
    [string]$ComPort = '',
    [ValidateSet('A','B','both')][string]$Scenario = 'both',
    [int]$TriggerSeconds = 10,
    [int]$TriggerRounds = 3,
    [int]$ObserveSeconds = 30
)

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'

# ---------------------------------------------------------------- constants
$SWITCH_VID = 'VID_231E'                 # Farjar switch
$UKEY_VID   = 'VID_287F'                 # downstream device (CFCA UKey)
$FAULT_ID   = 'VID_0000&PID_0002'        # Windows placeholder when descriptor read fails
$BAUD       = 115200

$ResultPath = Join-Path $PSScriptRoot 'swub2-probe-result.json'
$result = [ordered]@{
    Script        = 'swub2-supplier-probe'
    Started       = (Get-Date).ToString('o')
    Host          = $env:COMPUTERNAME
    OS            = (Get-CimInstance Win32_OperatingSystem).Caption
    ComPort       = $ComPort
    Scenario      = $Scenario
    TriggerSeconds= $TriggerSeconds
    TriggerRounds = $TriggerRounds
    ObserveSeconds= $ObserveSeconds
    Baselines     = @()
    ScenarioA     = @()
    ScenarioB     = @()
    Finished      = $null
}

# ---------------------------------------------------------------- logging
function Say($text) { Write-Host $text }
function Head($text) {
    Say ''
    Say ('=' * 78)
    Say ('  ' + $text)
    Say ('=' * 78)
}
function Stamp { (Get-Date).ToString('HH:mm:ss.fff') }
function Note($text) { Say ('  [' + (Stamp) + '] ' + $text) }

# ---------------------------------------------------------------- device state
function Get-Nodes([string]$pattern) {
    try {
        return @(Get-CimInstance Win32_PnPEntity -Filter "DeviceID LIKE '%$pattern%'" -ErrorAction SilentlyContinue)
    } catch { return @() }
}
function UkeyNodes {
    $n = Get-Nodes $UKEY_VID
    return @($n | Where-Object { $_.DeviceID -notlike "*$FAULT_ID*" })
}
function FaultNodes { return @(Get-Nodes $FAULT_ID) }
function UkeyCount  { return (UkeyNodes).Count }
function FaultCount { return (FaultNodes).Count }

function SwitchPorts {
    try {
        $sp = Get-CimInstance Win32_SerialPort -ErrorAction SilentlyContinue
        $hit = @($sp | Where-Object { $_.PNPDeviceID -like "*$SWITCH_VID*" })
        return @($hit | ForEach-Object { $_.DeviceID })
    } catch { return @() }
}

function Resolve-Port {
    if ($ComPort -ne '') {
        if (([System.IO.Ports.SerialPort]::GetPortNames()) -contains $ComPort) { return $ComPort }
        Say ("  WARNING: -ComPort $ComPort is not in the port list right now.")
        return $ComPort
    }
    $found = SwitchPorts
    if ($found.Count -ge 1) {
        Say ("  auto-detected switch port: " + ($found -join ', '))
        return $found[0]
    }
    $all = [System.IO.Ports.SerialPort]::GetPortNames() | Sort-Object -Unique
    if ($all.Count -eq 1) {
        Say ("  no VID match, using the only port present: " + $all[0])
        return $all[0]
    }
    return ''
}

# ---------------------------------------------------------------- serial io
function NewSerial([string]$port) {
    $p = New-Object System.IO.Ports.SerialPort
    $p.PortName  = $port
    $p.BaudRate  = $BAUD
    $p.Parity    = [System.IO.Ports.Parity]::None
    $p.DataBits  = 8
    $p.StopBits  = [System.IO.Ports.StopBits]::One
    $p.Handshake = [System.IO.Ports.Handshake]::None
    $p.ReadTimeout  = 300
    $p.WriteTimeout = 2000
    $p.NewLine      = "`n"
    return $p
}

# one command on a fresh connection: open -> write -> read -> close
function Send-Once([string]$port, [string]$cmd, [int]$waitMs) {
    $r = [ordered]@{
        At = (Stamp); Command = $cmd
        Open = $false; WriteOk = $false; Bytes = 0; Reply = ''
        OpenError = ''; WriteError = ''; ReadError = ''; CloseError = ''
    }
    $p = NewSerial $port
    try {
        $p.Open()
        $p.DtrEnable = $true
        $p.RtsEnable = $true
        $r.Open = $true
    } catch {
        $r.OpenError = ($_.Exception.Message -replace "`r|`n", ' ').Trim()
        try { $p.Dispose() } catch { }
        return $r
    }
    Start-Sleep -Milliseconds 350
    try { $p.DiscardInBuffer() } catch { }
    try {
        $p.Write($cmd + "`n")           # terminator is LF, not CRLF
        $r.WriteOk = $true
    } catch {
        $r.WriteError = ($_.Exception.Message -replace "`r|`n", ' ').Trim()
    }
    $sb = New-Object System.Text.StringBuilder
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $waitMs) {
        try {
            if ($p.BytesToRead -gt 0) { [void]$sb.Append($p.ReadExisting()) }
        } catch {
            $r.ReadError = ($_.Exception.Message -replace "`r|`n", ' ').Trim()
            break
        }
        Start-Sleep -Milliseconds 25
    }
    $r.Bytes = $sb.Length
    $r.Reply = ($sb.ToString() -replace "`r", '' -replace "`n", ' | ').Trim()
    try { $p.Close() } catch { $r.CloseError = ($_.Exception.Message -replace "`r|`n", ' ').Trim() }
    try { $p.Dispose() } catch { }
    return $r
}

function Probe-Port([string]$port) {
    $r = Send-Once $port 'STATUS' 1500
    if ($r.Open -and $r.Reply) { return 'OK' }
    if ($r.Open -and -not $r.Reply) { return 'OPEN-BUT-SILENT' }
    return 'OPEN-FAILED'
}

# ---------------------------------------------------------------- baseline
function Wait-HealthyBaseline([string]$port, [string]$what) {
    Say ''
    Say ('  --- building a clean baseline for ' + $what + ' ---')
    Say '  Unplug the switch USB cable, wait 5 seconds, plug it back in.'
    Say '  Then press Enter here.'
    [void](Read-Host '  ready')
    Say '  settling 12s ...'
    Start-Sleep -Seconds 12

    $snap = [ordered]@{
        At = (Stamp); What = $what
        UkeyNodes = 0; FaultNodes = 0; ControlPort = 'UNKNOWN'; Ports = ''
    }
    for ($i = 1; $i -le 6; $i++) {
        $snap.UkeyNodes  = UkeyCount
        $snap.FaultNodes = FaultCount
        $snap.ControlPort = Probe-Port $port
        $snap.Ports = (([System.IO.Ports.SerialPort]::GetPortNames() | Sort-Object -Unique) -join ',')
        Note ("check $i : UKey=$($snap.UkeyNodes)  fault=$($snap.FaultNodes)  control=$($snap.ControlPort)")
        if ($snap.UkeyNodes -ge 1 -and $snap.FaultNodes -eq 0 -and $snap.ControlPort -eq 'OK') { break }
        Start-Sleep -Seconds 4
    }
    $result.Baselines += $snap

    if ($snap.UkeyNodes -lt 1)     { Say '  BASELINE NOT HEALTHY: downstream device is not enumerating.'; return $false }
    if ($snap.FaultNodes -gt 0)    { Say '  BASELINE NOT HEALTHY: downstream sits in descriptor-failure (VID_0000).'; return $false }
    if ($snap.ControlPort -ne 'OK'){ Say '  BASELINE NOT HEALTHY: control port does not answer STATUS.'; return $false }
    Say '  baseline OK'
    return $true
}

# ---------------------------------------------------------------- scenario A
function Run-ScenarioA([string]$port) {
    Head ('SCENARIO A  target check : TRIGGER ' + $TriggerSeconds + ' x ' + $TriggerRounds)
    Say '  Question: does one TRIGGER N command reliably cut power and bring the'
    Say '            downstream device back, without breaking the control port?'

    if (-not (Wait-HealthyBaseline $port 'Scenario A')) { return }

    for ($round = 1; $round -le $TriggerRounds; $round++) {
        Say ''
        Say ('  ---- round ' + $round + ' / ' + $TriggerRounds + ' ----')
        $rec = [ordered]@{
            Round = $round; At = (Stamp)
            UkeyBefore = 0; Command = ('TRIGGER ' + $TriggerSeconds)
            Reply = ''; WriteOk = $false
            CutAtSec = $null; BackAtSec = $null
            UkeyAfter = 0; FaultAfter = 0
            ControlAfter = ''; FaultSeen = $false
            Verdict = ''
        }
        $rec.UkeyBefore = UkeyCount
        Note ("UKey before = $($rec.UkeyBefore)")

        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $send = Send-Once $port ('TRIGGER ' + $TriggerSeconds) 4000
        $rec.Reply   = $send.Reply
        $rec.WriteOk = $send.WriteOk
        if ($send.OpenError)  { Note ('open error  : ' + $send.OpenError) }
        if ($send.WriteError) { Note ('write error : ' + $send.WriteError) }
        Note ('reply : ' + $(if ($send.Reply) { $send.Reply } else { '(none)' }))

        $back = $false
        while ($sw.Elapsed.TotalSeconds -lt ($TriggerSeconds + 25)) {
            $u = UkeyCount
            $f = FaultCount
            $t = [math]::Round($sw.Elapsed.TotalSeconds, 2)
            if ($u -eq 0 -and $null -eq $rec.CutAtSec) {
                $rec.CutAtSec = $t
                Note ("t+{0,5}s  UKey GONE" -f $t)
            }
            if ($f -gt 0) { $rec.FaultSeen = $true }
            if ($null -ne $rec.CutAtSec -and $u -gt 0 -and $null -eq $rec.BackAtSec) {
                $rec.BackAtSec = $t
                Note ("t+{0,5}s  UKey BACK (nodes=$u)" -f $t)
                $back = $true
                break
            }
            Start-Sleep -Milliseconds 150
        }

        $rec.UkeyAfter    = UkeyCount
        $rec.FaultAfter   = FaultCount
        $rec.ControlAfter = Probe-Port $port

        if ($back -and -not $rec.FaultSeen -and $rec.ControlAfter -eq 'OK') {
            $rec.Verdict = 'PASS'
        } elseif ($back -and $rec.ControlAfter -ne 'OK') {
            $rec.Verdict = 'PASS-recovery / FAIL-control-port'
        } elseif (-not $back) {
            $rec.Verdict = 'FAIL-no-recovery'
        } else {
            $rec.Verdict = 'FAIL-fault-node'
        }
        Note ('control port after : ' + $rec.ControlAfter)
        Note ('fault node seen    : ' + $rec.FaultSeen)
        Note ('VERDICT            : ' + $rec.Verdict)
        $result.ScenarioA += $rec

        if ($rec.ControlAfter -ne 'OK') {
            Say ''
            Say '  Control port is no longer usable - stopping Scenario A here.'
            Say '  This is reportable evidence by itself.'
            break
        }
        if ($round -lt $TriggerRounds) {
            Say '  cooling down 60s before the next round ...'
            Start-Sleep -Seconds 60
        }
    }
}

# ---------------------------------------------------------------- scenario B
function Run-ScenarioB([string]$port) {
    Head 'SCENARIO B  known bug : ONE DATA command'
    Say '  Question: after a single DATA command,'
    Say '            (a) can the control port still be opened and answered?'
    Say '            (b) does the downstream device stay enumerated?'
    Say ''
    Say '  Do NOT send any further command after DATA. Just observe.'

    if (-not (Wait-HealthyBaseline $port 'Scenario B')) { return }

    $rec = [ordered]@{
        At = (Stamp); UkeyBefore = 0; FaultBefore = 0
        Command = 'DATA'; Reply = ''; WriteOk = $false
        OpenError = ''; WriteError = ''
        Timeline = @()
        UkeyAfter = 0; FaultAfter = 0
        ControlAfter = ''; PortAfter = ''
        Verdict = ''
    }
    $rec.UkeyBefore  = UkeyCount
    $rec.FaultBefore = FaultCount
    Note ("before : UKey=$($rec.UkeyBefore)  fault=$($rec.FaultBefore)")

    $send = Send-Once $port 'DATA' 2500
    $rec.Reply   = $send.Reply
    $rec.WriteOk = $send.WriteOk
    $rec.OpenError  = $send.OpenError
    $rec.WriteError = $send.WriteError
    Note ('reply : ' + $(if ($send.Reply) { $send.Reply } else { '(none)' }))
    if ($send.OpenError)  { Note ('open error  : ' + $send.OpenError) }
    if ($send.WriteError) { Note ('write error : ' + $send.WriteError) }

    Say ''
    Say ('  observing for ' + $ObserveSeconds + 's without sending anything ...')
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $lastSig = ''
    while ($sw.Elapsed.TotalSeconds -lt $ObserveSeconds) {
        $u = UkeyCount
        $f = FaultCount
        $t = [math]::Round($sw.Elapsed.TotalSeconds, 1)
        $sig = "$u/$f"
        if ($sig -ne $lastSig) {
            $rec.Timeline += [ordered]@{ AtSec = $t; Ukey = $u; Fault = $f }
            Note ("t+{0,5}s  UKey={1}  fault={2}" -f $t, $u, $f)
            $lastSig = $sig
        }
        Start-Sleep -Milliseconds 200
    }

    $rec.UkeyAfter    = UkeyCount
    $rec.FaultAfter   = FaultCount
    $rec.PortAfter    = (([System.IO.Ports.SerialPort]::GetPortNames() | Sort-Object -Unique) -join ',')
    $rec.ControlAfter = Probe-Port $port

    Note ('after : UKey=' + $rec.UkeyAfter + '  fault=' + $rec.FaultAfter)
    Note ('ports listed : [' + $rec.PortAfter + ']')
    Note ('control port : ' + $rec.ControlAfter)

    $reproduced = $false
    $why = @()
    if ($rec.ControlAfter -ne 'OK') { $reproduced = $true; $why += ('control port ' + $rec.ControlAfter) }
    if ($rec.FaultAfter -gt 0)      { $reproduced = $true; $why += 'downstream in descriptor-failure' }
    if ($rec.Reply -eq '' -and $rec.WriteError -ne '') { $reproduced = $true; $why += 'DATA write failed' }

    if ($reproduced) {
        $rec.Verdict = 'REPRODUCED - ' + ($why -join ' + ')
    } else {
        $rec.Verdict = 'NOT REPRODUCED in this run'
    }
    Note ('VERDICT : ' + $rec.Verdict)
    $result.ScenarioB += $rec
}

# ---------------------------------------------------------------- main
try {
    Head 'SWUB2 supplier probe'
    Say ('  host      : ' + $env:COMPUTERNAME)
    Say ('  time      : ' + (Stamp))
    Say ('  serial    : ' + $BAUD + ' bps, 8N1, no flow control, DTR+RTS on, terminator = LF')
    Say ('  scenarios : ' + $Scenario)

    $port = Resolve-Port
    if (-not $port) {
        Say ''
        Say '  ERROR: no serial port found.'
        Say '         Plug the switch in, or pass -ComPort COMx explicitly.'
        Say ('         ports now: [' + ((([System.IO.Ports.SerialPort]::GetPortNames() | Sort-Object -Unique)) -join ',') + ']')
        $result['Error'] = 'no serial port'
        exit 2
    }
    $result.ComPort = $port
    Say ('  using port: ' + $port)

    Say ''
    Say '  switch nodes : '
    Get-Nodes $SWITCH_VID | ForEach-Object { Say ('    ' + $_.Status + '  ' + $_.DeviceID) }
    Say ('  downstream nodes : ' + (UkeyCount))
    Say ('  fault nodes      : ' + (FaultCount))

    if ($Scenario -eq 'A' -or $Scenario -eq 'both') { Run-ScenarioA $port }
    if ($Scenario -eq 'B' -or $Scenario -eq 'both') { Run-ScenarioB $port }

    $result.Finished = (Get-Date).ToString('o')

    Head 'SUMMARY'
    if ($result.ScenarioA.Count -gt 0) {
        Say '  Scenario A (TRIGGER):'
        foreach ($r in $result.ScenarioA) {
            $cut = if ($null -ne $r.CutAtSec) { "$($r.CutAtSec)s" } else { 'never' }
            $bck = if ($null -ne $r.BackAtSec) { "$($r.BackAtSec)s" } else { 'never' }
            Say ("    round {0} : cut={1}  back={2}  control={3}  -> {4}" -f $r.Round, $cut, $bck, $r.ControlAfter, $r.Verdict)
        }
    }
    if ($result.ScenarioB.Count -gt 0) {
        Say '  Scenario B (single DATA):'
        foreach ($r in $result.ScenarioB) {
            Say ("    UKey {0} -> {1}   fault={2}   control={3}   -> {4}" -f $r.UkeyBefore, $r.UkeyAfter, $r.FaultAfter, $r.ControlAfter, $r.Verdict)
        }
    }

    $json = $result | ConvertTo-Json -Depth 8
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($ResultPath, $json, $utf8)
    Say ''
    Say ('  raw result written to: ' + $ResultPath)
    Say '  Please send that file back together with the console text.'
    Say ''
}
catch {
    Say ''
    Say ('FATAL: ' + $_.Exception.Message)
    Say ($_.ScriptStackTrace)
    $result['Fatal'] = $_.Exception.Message
    try {
        $json = $result | ConvertTo-Json -Depth 8
        [System.IO.File]::WriteAllText($ResultPath, $json, (New-Object System.Text.UTF8Encoding($false)))
    } catch { }
    exit 1
}
