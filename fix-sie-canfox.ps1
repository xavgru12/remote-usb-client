<#
.SYNOPSIS
    Fixes the Sontheim SiE Multiinterface ("CANfox") CAN interface on the
    Windows USB/IP client.

.DESCRIPTION
    The SiE device (VID_152A&PID_8427) is a composite device:
        MI_00  CIF 1.N.0.0   - CAN channel  -> driver service SiE_USB20
        MI_01  CANfoxRS232   - COM port     -> driver service SiE_RS232

    Symptom: X1FlashWriter "Connect" with Can API = CANfox fails with
             "Failed to open CAN driver! (OpenCanDriver code:1)".

    Root cause:
        The CAN-interface driver package (Sontheim "CANfox", sie_usb20_64.inf
        matching USB\VID_152A&PID_8427&MI_00) was removed from the Windows
        driver store. Every fresh enumeration of the CAN interface - local
        USB or USB/IP - then fails with CM_PROB_FAILED_INSTALL (28) and the
        device node becomes a phantom. This is NOT a USB/IP problem.

    Fix:
        1. re-publish the driver package from the Sontheim install folder
           (pnputil /add-driver ... /install)
        2. rescan / re-attach so the CAN interface re-enumerates
        3. verify the node is bound to SiE_USB20

    Run from an interactive session (UAC prompt appears). Run again any
    time Connect fails with the CANfox driver error.
#>
[CmdletBinding()]
param(
    # Reboot automatically if the fix did not succeed.
    [switch]$RebootIfBroken
)

$ErrorActionPreference = 'Continue'

# --- configuration -----------------------------------------------------
$Usbip      = 'C:\Program Files\usbip\usbip.exe'
$Server     = 'xaver-ThinkCentre-M720t'    # USB/IP server (office LAN/mDNS)
$BusId      = '1-4.2.1'                    # SiE device bus-ID on the server
$VidPid     = 'VID_152A&PID_8427'          # Sontheim SiE Multiinterface
$VidPidPort = '152a:8427'                  # as printed by `usbip port`
$Service    = 'SiE_USB20'                  # driver service for the CAN interface
$Mi00Key    = "HKLM:\SYSTEM\CurrentControlSet\Enum\USB\$VidPid&MI_00"
$LogPath    = 'C:\binary\usbip\fix-sie-canfox.log'
# Sontheim install folders that contain the CAN interface driver package.
$DriverInfCandidates = @(
    'C:\Program Files (x86)\Sontheim\MT_Api\7.4.81.0\Driver\CanUSB20\sie_usb20_64.inf',
    'C:\Program Files (x86)\Sontheim\MT_Api\7.4.81.0\Driver\CanUSB\SieUsb64.inf'
)
# ------------------------------------------------------------------------

function Write-Log {
    param([string]$Message)
    $line = '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    Write-Host $line
    Add-Content -Path $LogPath -Value $line -Encoding UTF8
}

# Must be an interactive session (UAC prompts need a desktop).
if (-not [Environment]::UserInteractive) {
    Write-Host 'This script must be run from an interactive session (it shows a UAC prompt).'
    exit 2
}

# Self-elevate when not already running as administrator.
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host 'Not elevated - requesting elevation (click "Yes" on the UAC prompt)...'
    $proc = Start-Process -FilePath 'powershell.exe' -Verb RunAs -PassThru -Wait -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass',
        '-File', ('"{0}"' -f $PSCommandPath)
    )
    exit $proc.ExitCode
}

Write-Log '=== fix-sie-canfox started (elevated) ==='

# 1. Is the CAN-interface driver package still published in the store?
$published = Get-ChildItem 'C:\Windows\INF' -Filter 'oem*.inf' -ErrorAction SilentlyContinue |
    Where-Object { (Get-Content $_.FullName -Raw -ErrorAction SilentlyContinue) -match '8427&MI_00|SiE_USB20' }
if ($published) {
    Write-Log ("CAN driver package is published: {0}" -f ($published.Name -join ', '))
} else {
    Write-Log 'CAN driver package is MISSING from the driver store - re-publishing...'
    $inf = $DriverInfCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $inf) {
        Write-Log 'ERROR: no Sontheim driver INF found on disk. Reinstall the Sontheim MT_Api package.'
        exit 1
    }
    Write-Log "Using driver INF: $inf"
    $r = pnputil /add-driver $inf /install 2>&1 | Out-String
    Write-Log ("add-driver result: " + ($r -replace "`r`n", ' '))
    Start-Sleep -Seconds 5
}

# 2. Make sure the device is present and re-enumerate it.
$attached = & $Usbip port 2>$null | Select-String -Pattern $VidPidPort
if (-not $attached) {
    # Not on USB/IP - either it is attached locally or not at all.
    # Try a rescan first; if the CAN node still has no driver, attach via USB/IP.
    pnputil /scan-devices 2>&1 | Out-Null
    Start-Sleep -Seconds 10
}

function Get-NodeStates {
    Get-ChildItem $Mi00Key -ErrorAction SilentlyContinue | ForEach-Object {
        $d = Get-ItemProperty $_.PSPath
        [pscustomobject]@{ Name = $_.PSChildName; Service = $d.Service; Flags = $d.ConfigFlags; Driver = $d.Driver }
    }
}

$broken = @(Get-NodeStates | Where-Object { $_.Service -ne $Service } | ForEach-Object { $_.Name })
if ($broken.Count -gt 0) {
    Write-Log 'CAN node still unbound - removing broken nodes and re-attaching over USB/IP...'
    # Remove broken nodes (elevated pnputil works on these).
    foreach ($n in $broken) {
        $inst = "USB\$VidPid&MI_00\$n"
        pnputil /remove-device $inst 2>&1 | Out-Null
    }
    foreach ($n in $broken) {
        $regPath = "SYSTEM\CurrentControlSet\Enum\USB\$VidPid&MI_00\$n"
        try { [Microsoft.Win32.Registry]::LocalMachine.DeleteSubKeyTree($regPath, $false) } catch { }
    }
    # Detach from USB/IP if attached, then attach fresh.
    $ctx = & $Usbip port 2>$null | Select-String -Pattern $VidPidPort -Context 1,0
    if ($ctx) {
        $port = [regex]::Match(($ctx.Context.PreContext[0] -join ''), 'Port (\d+):').Groups[1].Value
        if ($port) {
            Write-Log "Detaching from vhci port $port..."
            & $Usbip detach -p $port 2>&1 | ForEach-Object { Write-Log $_ }
            Start-Sleep -Seconds 4
        }
    }
    Write-Log 'Attaching over USB/IP...'
    & $Usbip attach -r $Server -b $BusId 2>&1 | ForEach-Object { Write-Log $_ }
    Start-Sleep -Seconds 12
}

# 3. Verify.
$states = @(Get-NodeStates)
$states | ForEach-Object { Write-Log ("MI_00 node {0}: Service={1} Flags={2} Driver={3}" -f $_.Name, $_.Service, $_.Flags, $_.Driver) }
$broken = @($states | Where-Object { $_.Service -ne $Service } | ForEach-Object { $_.Name })

if ($broken.Count -gt 0) {
    Write-Log ("STILL BROKEN: {0}" -f ($broken -join ', '))
    if ($RebootIfBroken) {
        Write-Log 'Reboot requested - restarting in 30 seconds...'
        shutdown /r /t 30 /c 'fix-sie-canfox: reboot to rebuild USB device nodes'
    } else {
        Write-Log 'Recommendation: reboot the PC (shutdown /r /t 0), then rerun this script.'
    }
    exit 1
}

Write-Log 'OK - the CANfox CAN interface is healthy. Select "CANfox" in X1FlashWriter and click Connect.'
Write-Log '=== fix-sie-canfox done ==='
exit 0
