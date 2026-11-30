<#
.SYNOPSIS
    Safe, reversible Windows registry configuration targeting ONLY NVIDIA CMP 170HX GPUs
    (VEN_10DE&DEV_20C2, and optionally DEV_2082) across ANY PCIe slot or multi-GPU count.
    Never modifies any other NVIDIA, AMD, or Intel display adapter, PCI bridge, or storage driver.

.DESCRIPTION
    Enables GSP-RM (EnableGpuFirmware=1) and PCIe Gen2/Gen3/Gen4 link speed support
    (RmForceEnableGen2=1, RMPcieLinkSpeed=0x15) per-device in the Display Class registry
    so stock, signed Windows NVIDIA drivers accept pre-boot unlocked 80 GiB / Full SM / Gen4 cards
    without binary patching or Test Signing.

.EXAMPLE
    .\configure_registry.ps1 -Status
    .\configure_registry.ps1 -Apply
    .\configure_registry.ps1 -Apply -MaxGen 3
    .\configure_registry.ps1 -Apply -Include10GB
    .\configure_registry.ps1 -Revert
#>
param(
    [switch]$Status,
    [switch]$Apply,
    [ValidateSet(2, 3, 4)]
    [int]$MaxGen = 4,
    [switch]$Include10GB,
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

function Show-Status {
    Write-Host "Found $($TargetKeys.Count) CMP 170HX Windows device key(s):`n" -ForegroundColor Cyan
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

# Bitmask: 0x1 = Gen2, 0x4 = Gen3, 0x10 = Gen4
$speedMask = switch ($MaxGen) {
    2 { 0x01 }
    3 { 0x05 }
    4 { 0x15 }
}

foreach ($k in $TargetKeys) {
    Set-ItemProperty -Path $k.PSPath -Name 'EnableGpuFirmware' -Value 1 -Type DWord
    Set-ItemProperty -Path $k.PSPath -Name 'RmForceEnableGen2' -Value 1 -Type DWord
    Set-ItemProperty -Path $k.PSPath -Name 'RMPcieLinkSpeed'   -Value $speedMask -Type DWord
    Write-Host ("  [+] {0}: EnableGpuFirmware=1, RmForceEnableGen2=1, RMPcieLinkSpeed=0x{1:X} (up to Gen{2})" -f $k.PSChildName, $speedMask, $MaxGen) -ForegroundColor Green
}

Show-Status
Write-Host "`nIMPORTANT: Perform a FULL RESTART (Start -> Restart; avoid Fast Startup / Hibernate) to apply." -ForegroundColor Cyan
Write-Host "To revert at any time: .\configure_registry.ps1 -Revert" -ForegroundColor Gray
