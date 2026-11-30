<#
.SYNOPSIS
    Universal mode switcher and pre-boot log reader for \EFI\CMPPREBOOT\{config.txt,probe.log}.
    Works across Windows-only ESPs, Linux/GRUB ESPs, and removable USB boot sticks.

.EXAMPLE
    .\switch_mode.ps1 -ReadLog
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

    [switch]$ReadLog
)

$ErrorActionPreference = 'Stop'

function Invoke-PrebootDirAction {
    param([string]$Dir, [string]$Label)
    $cfg = Join-Path $Dir 'config.txt'
    $log = Join-Path $Dir 'probe.log'

    if ($ReadLog) {
        if (Test-Path $log) {
            Write-Host "=== [$Label] \EFI\CMPPREBOOT\probe.log ===" -ForegroundColor Cyan
            Get-Content $log
        } else {
            Write-Host "[$Label] No probe.log found yet." -ForegroundColor Yellow
        }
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
        Write-Host "[+] Updated [$Label] $cfg -> mode='$Mode' (device=$DeviceId)" -ForegroundColor Green
        Get-Content $cfg
    }
}

if (-not $Mode -and -not $ReadLog) {
    Write-Host "Specify -Mode <ss-only|full-80g|full-80g-gen3|full-80g-gen4|off> and/or -ReadLog." -ForegroundColor Yellow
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
