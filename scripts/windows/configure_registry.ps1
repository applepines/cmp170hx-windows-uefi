<#
.SYNOPSIS
    Safe, reversible Windows registry configuration targeting ONLY NVIDIA CMP 170HX GPUs
    (VEN_10DE&DEV_20C2, and optionally DEV_2082) across ANY PCIe slot or multi-GPU count.
    Never modifies any other NVIDIA, AMD, or Intel display adapter, PCI bridge, or storage driver.

.DESCRIPTION
    Safety checks included:
      - Verifies gsp_tu10x.bin exists in DriverStore before setting EnableGpuFirmware=1
        (prevents Code 43 on stripped/NVCleanstall driver installs).
      - Exports timestamped .reg backups of every targeted key before writing.
      - Checks Windows Fast Startup (HiberbootEnabled) and warns if enabled.

.EXAMPLE
    .\configure_registry.ps1 -Status
    .\configure_registry.ps1 -Apply
    .\configure_registry.ps1 -Apply -MaxGen 3
    .\configure_registry.ps1 -Apply -DisableFastStartup
    .\configure_registry.ps1 -Revert
#>
param(
    [switch]$Status,
    [switch]$Apply,
    [ValidateSet(2, 3, 4)]
    [int]$MaxGen = 4,
    [switch]$Include10GB,
    [switch]$DisableFastStartup,
    [switch]$ForceWithoutGspCheck,
    [switch]$Revert
)

$ErrorActionPreference = 'Stop'
$DisplayClassPath = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
$DevicePattern = if ($Include10GB) { '(?i)ven_10de&dev_(20c2|2082)' } else { '(?i)ven_10de&dev_20c2' }

$TargetKeys = @()
Get-ChildItem $DisplayClassPath -ErrorAction SilentlyContinue |
    Where-Object { $_.PSChildName -match '^\d{4}$' } |
    ForEach-Object {
        $props = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue
        if ($props.MatchingDeviceId -and $props.MatchingDeviceId -match $DevicePattern) {
            $TargetKeys += $_
        }
    }

if ($TargetKeys.Count -eq 0) {
    Write-Error "No matching NVIDIA CMP 170HX entry found under Windows Display Class ($DevicePattern)."
    exit 1
}

function Test-GspFirmwarePresent {
    $store = Join-Path $env:SystemRoot 'System32\DriverStore\FileRepository'
    $bins = Get-ChildItem -Path $store -Filter 'gsp_tu10x.bin' -Recurse -ErrorAction SilentlyContinue
    return ($null -ne $bins -and @($bins).Count -gt 0)
}

function Get-FastStartupState {
    $sp = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -Name 'HiberbootEnabled' -ErrorAction SilentlyContinue
    if ($null -ne $sp) { return [int]$sp.HiberbootEnabled }
    return 0
}

function Show-Status {
    $gspFound = Test-GspFirmwarePresent
    $fastBoot = Get-FastStartupState
    Write-Host "Found $($TargetKeys.Count) CMP 170HX Windows device key(s) | gsp_tu10x.bin in DriverStore: $gspFound | FastStartup: $(if ($fastBoot -eq 1) { 'ENABLED (use Full Restart!)' } else { 'Disabled' })`n" -ForegroundColor Cyan
    foreach ($k in $TargetKeys) {
        $p = Get-ItemProperty $k.PSPath
        Write-Host "=== Key $($k.PSChildName) | $($p.DriverDesc) ($($p.MatchingDeviceId)) ===" -ForegroundColor Cyan
        Write-Host "  DriverVersion     : $($p.DriverVersion)"
        Write-Host "  EnableGpuFirmware : $(if ($null -ne $p.EnableGpuFirmware) { $p.EnableGpuFirmware } else { '<not set (default: Legacy CPU-RM)>' })"
        Write-Host "  RmForceEnableGen2 : $(if ($null -ne $p.RmForceEnableGen2) { $p.RmForceEnableGen2 } else { '<not set>' })"
        Write-Host "  RMPcieLinkSpeed   : $(if ($null -ne $p.RMPcieLinkSpeed) { '0x' + ('{0:X}' -f $p.RMPcieLinkSpeed) } else { '<not set>' })"
    }
}

if ($Status -or (-not $Apply -and -not $Revert)) {
    Show-Status
    exit 0
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Error "Administrator privileges are required for HKLM registry writes. Re-run PowerShell as Administrator."
    exit 1
}

if ($Revert) {
    foreach ($k in $TargetKeys) {
        foreach ($name in @('EnableGpuFirmware', 'RmForceEnableGen2', 'RMPcieLinkSpeed')) {
            $p = Get-ItemProperty $k.PSPath -Name $name -ErrorAction SilentlyContinue
            if ($null -ne $p) {
                Remove-ItemProperty -Path $k.PSPath -Name $name
                Write-Host "  [-] Removed $name from $($k.PSChildName)" -ForegroundColor Yellow
            }
        }
    }
    Show-Status
    Write-Host "`nReverted all CMP 170HX registry overrides to stock. Perform a FULL RESTART to apply." -ForegroundColor Green
    exit 0
}

if (-not $ForceWithoutGspCheck -and -not (Test-GspFirmwarePresent)) {
    Write-Error "SAFETY ABORT: gsp_tu10x.bin was not found in System32\DriverStore\FileRepository! Install a full stock NVIDIA driver package (do not strip GSP firmware with NVCleanstall) before enabling EnableGpuFirmware=1."
    exit 1
}

$backupDir = Join-Path $PSScriptRoot '..\..\backups'
New-Item -ItemType Directory -Force -Path $backupDir | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

# Bitmask: 0x1 = Gen2, 0x4 = Gen3, 0x10 = Gen4
$speedMask = switch ($MaxGen) {
    2 { 0x01 }
    3 { 0x05 }
    4 { 0x15 }
}

foreach ($k in $TargetKeys) {
    $regKeyNative = "HKLM\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}\$($k.PSChildName)"
    $bakFile = Join-Path $backupDir "cmp170hx-key-$($k.PSChildName)-$stamp.reg"
    & reg.exe export $regKeyNative $bakFile /y | Out-Null
    Write-Host "  [backup] Saved $bakFile" -ForegroundColor Gray

    Set-ItemProperty -Path $k.PSPath -Name 'EnableGpuFirmware' -Value 1 -Type DWord
    Set-ItemProperty -Path $k.PSPath -Name 'RmForceEnableGen2' -Value 1 -Type DWord
    Set-ItemProperty -Path $k.PSPath -Name 'RMPcieLinkSpeed'   -Value $speedMask -Type DWord
    Write-Host ("  [+] {0}: EnableGpuFirmware=1, RmForceEnableGen2=1, RMPcieLinkSpeed=0x{1:X} (up to Gen{2})" -f $k.PSChildName, $speedMask, $MaxGen) -ForegroundColor Green
}

if ($DisableFastStartup) {
    Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -Name 'HiberbootEnabled' -Value 0 -Type DWord
    Write-Host "  [+] Disabled Windows Fast Startup (HiberbootEnabled=0) so Shutdown performs a true cold UEFI boot." -ForegroundColor Green
} elseif ((Get-FastStartupState) -eq 1) {
    Write-Warning "Windows Fast Startup (HiberbootEnabled=1) is currently ON. Always use 'Restart' (not 'Shut down') or pass -DisableFastStartup so UEFI pre-boot runs on power-on."
}

Show-Status
Write-Host "`nIMPORTANT: Perform a FULL RESTART (Start -> Restart) to apply." -ForegroundColor Cyan
Write-Host "To revert at any time: .\configure_registry.ps1 -Revert" -ForegroundColor Gray
