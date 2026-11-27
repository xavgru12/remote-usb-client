# usbip-reconfigure-hostname.ps1
# Switch all USB/IP devices to a chosen server (home relay or office server).
# Must be run elevated.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\usbip-reconfigure-hostname.ps1            # prompts for home/office
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\usbip-reconfigure-hostname.ps1 -Site home
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\usbip-reconfigure-hostname.ps1 -Site office
#
# Does NOT hardcode bus-IDs (they are not stable): it updates the $Server used
# by the keepalive script usbip-bind-all.ps1, then lets the service re-discover
# and re-attach everything through the selected server.

param(
    [ValidateSet('home', 'office')]
    [string]$Site,
    [string]$BindScript = 'C:\binary\usbip\usbip-bind-all.ps1'
)

# If no site was passed on the command line, ask the user.
if (-not $Site) {
    $answer = Read-Host "Which server do you want to use? [home/office] (home = Ubuntu Tailscale relay, office = office server) [home]"
    if ([string]::IsNullOrWhiteSpace($answer)) { $Site = 'home' }
    else { $Site = $answer.Trim().ToLowerInvariant() }

    while ($Site -notin @('home', 'office')) {
        Write-Host "Invalid choice '$Site'. Please enter 'home' or 'office'."
        $answer = Read-Host "Which server do you want to use? [home/office] [home]"
        if ([string]::IsNullOrWhiteSpace($answer)) { $Site = 'home' }
        else { $Site = $answer.Trim().ToLowerInvariant() }
    }
}

# Selectable servers
$servers = @{
    home   = '192.168.1.51'             # Ubuntu Tailscale relay
    office = 'xaver-ThinkCentre-M720t'  # office server (original value; mDNS -> 192.168.10.82)
}
$NewServer = $servers[$Site]

$ErrorActionPreference = 'Continue'
$log = 'C:\binary\usbip\usbip-reconfigure.log'
Start-Transcript -Path $log -Force

$usbip = 'C:\Program Files\usbip\usbip.exe'
$nssm  = 'C:\ProgramData\chocolatey\bin\nssm.exe'
$svc   = 'usbip-bindall'

Write-Output "== Site: '$Site' -> server: '$NewServer' =="
Write-Output "== Bind script: $BindScript =="

Write-Output "== Stop service =="
& $nssm stop $svc 2>&1 | Write-Output
Start-Sleep -Seconds 2
& $nssm status $svc 2>&1 | Write-Output

Write-Output "== Detach all =="
& $usbip detach --all 2>&1 | Write-Output
Start-Sleep -Seconds 1

Write-Output "== Clear stash (drop old server entries) =="
& $usbip port --stash 2>&1 | Write-Output

Write-Output "== Update server in usbip-bind-all.ps1 to '$NewServer' =="
$raw = Get-Content -LiteralPath $BindScript -Raw
$pattern = '(?m)^\$Server\s*=\s*''[^'']*'''
$replacement = "`$Server   = '" + $NewServer + "'"
$raw = [regex]::Replace($raw, $pattern, $replacement)
Set-Content -LiteralPath $BindScript -Value $raw -NoNewline -Encoding ASCII
Select-String -LiteralPath $BindScript -Pattern '\$Server\s*=' | ForEach-Object { Write-Output ("  now: " + $_.Line.Trim()) }

Write-Output "== Start service (auto-discovers + attaches via new server) =="
& $nssm start $svc 2>&1 | Write-Output
Start-Sleep -Seconds 5

Write-Output "== Final imported devices =="
& $usbip port 2>&1 | Write-Output
Write-Output "== Stashed devices =="
& $usbip list --stashed 2>&1 | Write-Output

Write-Output "== Service status =="
& $nssm status $svc 2>&1 | Write-Output
Write-Output "== done =="
Stop-Transcript
