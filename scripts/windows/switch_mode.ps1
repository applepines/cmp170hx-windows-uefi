<#
.SYNOPSIS
    Universal mode switcher, crash-guard inspector/resetter, and pre-boot log reader for \EFI\CMPPREBOOT\.
    Works across Windows-only ESPs, Linux/GRUB ESPs, and removable USB boot sticks.

.EXAMPLE
    .\switch_mode.ps1 -ReadLog
    .\switch_mode.ps1 -ClearLock
    .\switch_mode.ps1 -Mode full-80g-gen3
    .\switch_mode.ps1 -Mode full-80g-gen4
    .\switch_mode.ps1 -UsbDrive E -Mode full-80g-gen4 -ReadLog
#>
param(
    [ValidateSet('ss-only', 'full-80g', 'full-80g-gen3', 'full-80g-gen4', 'off')]
    [string]$Mode,

    [string]$DeviceId = '0x20c2',

    [ValidatePattern('^[A-Za-z]:?$')]
    [string]$UsbDrive,

    [switch]$ClearLock,
    [switch]$ReadLog
)

$ErrorActionPreference = 'Stop'

function Show-GuardStatus([string]$GuardPath, [string]$Label) {
    if (-not (Test-Path $GuardPath)) {
        Write-Host "[$Label] Safe-Guard: not initialized yet (will initialize automatically on next boot)" -ForegroundColor Gray
        return
    }
    $b = [System.IO.File]::ReadAllBytes($GuardPath)
    $u = if ($b.Length -ge 1) { [char]$b[0] } else { '?' }
    $o = if ($b.Length -ge 2) { [char]$b[1] } else { '_' }
    $uDesc = switch ($u) {
        'C' { 'Clean (normal)' }
        'I' { 'IN-FLIGHT CRASH DETECTED (will latch Safe Passthrough on next boot)' }
        'L' { 'SAFE-LOCKED (GPU unlock currently bypassed; run -ClearLock or -Mode to re-enable)' }
        default { "Unknown ($u)" }
    }
    $oDesc = if ($o -eq '_') { 'Disabled' } else { "Armed (consecutive unconfirmed boots: $o / 2)" }
    $color = if ($u -eq 'C' -and ($o -eq '_' -or $o -eq '0')) { 'Green' } else { 'Yellow' }
    Write-Host "[$Label] Safe-Guard: UEFI=$uDesc | OS-Watchdog=$oDesc" -ForegroundColor $color
}

function Reset-GuardLock([string]$GuardPath, [string]$Label) {
    $osByte = [byte]0x5F # '_'
    if (Test-Path $GuardPath) {
        $old = [System.IO.File]::ReadAllBytes($GuardPath)
        if ($old.Length -ge 2 -and $old[1] -ge 0x30 -and $old[1] -le 0x39) { $osByte = [byte]0x30 }
    }
    [System.IO.File]::WriteAllBytes($GuardPath, [byte[]]@(0x43, $osByte))
    Write-Host "[+] Cleared Safe-Guard lock on [$Label] ($GuardPath)" -ForegroundColor Green
}

function Invoke-PrebootDirAction {
    param([string]$Dir, [string]$Label)
    $cfg   = Join-Path $Dir 'config.txt'
    $log   = Join-Path $Dir 'probe.log'
    $guard = Join-Path $Dir 'guard.state'

    Show-GuardStatus -GuardPath $guard -Label $Label

    if ($ClearLock) {
        New-Item -ItemType Directory -Force -Path $Dir | Out-Null
        Reset-GuardLock -GuardPath $guard -Label $Label
    }

    if ($Mode) {
        New-Item -ItemType Directory -Force -Path $Dir | Out-Null
        $content = switch ($Mode) {
            'ss-only'       { "version=1`nscope=all`ndevice=$DeviceId`ninitialize=0x2`n" }
            'full-80g'      { "version=1`nscope=all`ndevice=$DeviceId`ninitialize=0x1`n" }
            'full-80g-gen3' { "version=1`nscope=all`ndevice=$DeviceId`ninitialize=0x1`npcie=0x3`n" }
            'full-80g-gen4' { "version=1`nscope=all`ndevice=$DeviceId`ninitialize=0x1`npcie=0x4`n" }
            'off'           { "version=1`nscope=all`ndevice=$DeviceId`n" }
        }
        [System.IO.File]::WriteAllText($cfg, $content, (New-Object System.Text.UTF8Encoding($false)))
        Reset-GuardLock -GuardPath $guard -Label $Label
        Write-Host "[+] Updated [$Label] $cfg -> mode='$Mode' (device=$DeviceId)" -ForegroundColor Green
        Get-Content $cfg
    }

    if ($ReadLog) {
        if (Test-Path $log) {
            Write-Host "=== [$Label] \EFI\CMPPREBOOT\probe.log ===" -ForegroundColor Cyan
            Get-Content $log
        } else {
            Write-Host "[$Label] No probe.log found yet." -ForegroundColor Yellow
        }
    }
}

if (-not $Mode -and -not $ReadLog -and -not $ClearLock) {
    Write-Host "Specify -Mode <ss-only|full-80g|full-80g-gen3|full-80g-gen4|off>, -ClearLock, and/or -ReadLog." -ForegroundColor Yellow
    exit 0
}

if ($UsbDrive) {
    $letter = $UsbDrive.TrimEnd(':').ToUpper()
    $dir = "${letter}:\EFI\CMPPREBOOT"
    Invoke-PrebootDirAction -Dir $dir -Label "USB ${letter}:"
    exit 0
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Error "Administrator privileges are required to mount EFI System Partitions (or pass -UsbDrive <letter>)."
    exit 1
}

$Esps = Get-Partition | Where-Object { $_.GptType -eq '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}' }
$UsedLetters = (Get-Volume | Where-Object { $_.DriveLetter }).DriveLetter
$TempLetter = ([char[]]([char]'S'..[char]'Z') | Where-Object { $_ -notin $UsedLetters } | Select-Object -First 1)

$matched = 0
foreach ($esp in $Esps) {
    $added = $false
    $letter = $esp.DriveLetter
    try {
        if (-not $letter) {
            Set-Partition -DiskNumber $esp.DiskNumber -PartitionNumber $esp.PartitionNumber -NewDriveLetter $TempLetter
            $letter = $TempLetter
            $added = $true
            Start-Sleep -Milliseconds 400
        }
        $dir = "${letter}:\EFI\CMPPREBOOT"
        if (Test-Path $dir) {
            $matched++
            Invoke-PrebootDirAction -Dir $dir -Label "Disk $($esp.DiskNumber) Part $($esp.PartitionNumber)"
        }
    } finally {
        if ($added) {
            Remove-PartitionAccessPath -DiskNumber $esp.DiskNumber -PartitionNumber $esp.PartitionNumber -AccessPath "${TempLetter}:\" -ErrorAction SilentlyContinue
        }
    }
}

if ($matched -eq 0) {
    Write-Error "No \EFI\CMPPREBOOT directory found on any ESP. Run install_esp.ps1 or install_usb.ps1 first."
    exit 1
}
