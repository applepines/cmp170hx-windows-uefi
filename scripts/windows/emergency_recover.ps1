<#
.SYNOPSIS
    1-Click Emergency Recovery script (works in normal Windows, Windows Safe Mode, or WinRE).

.DESCRIPTION
    Immediately neutralizes all pre-boot GPU modifications and Windows driver overrides:
      1. Latches Safe Passthrough ('L_') and sets config.txt to 'off' on all ESPs and connected USB sticks
         (or removes \EFI\CMPPREBOOT completely if -RemoveEspFiles is passed).
      2. Removes CMP170HX-BootGuard scheduled task if present.
      3. Reverts EnableGpuFirmware, RmForceEnableGen2, and RMPcieLinkSpeed on all CMP 170HX registry keys.
      4. Optionally removes custom UEFI bcdedit entry matching 'CMP 170HX Pre-Boot Unlock' (-RemoveBootEntry)
         while NEVER touching stock {bootmgr} (Windows Boot Manager).

.EXAMPLE
    .\emergency_recover.ps1
    .\emergency_recover.ps1 -RemoveEspFiles -RemoveBootEntry
#>
param(
    [switch]$RemoveEspFiles,
    [switch]$RemoveBootEntry
)

$ErrorActionPreference = 'Continue'

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Error "Run PowerShell as Administrator."
    exit 1
}

Write-Host "=== [1/4] Disarming OS Watchdog Task ===" -ForegroundColor Cyan
Unregister-ScheduledTask -TaskName 'CMP170HX-BootGuard' -Confirm:$false -ErrorAction SilentlyContinue

Write-Host "=== [2/4] Neutralizing \EFI\CMPPREBOOT on Removable Drives & ESPs ===" -ForegroundColor Cyan
Get-Volume | Where-Object { $_.DriveLetter -and $_.DriveType -eq 'Removable' } | ForEach-Object {
    $dir = "$($_.DriveLetter):\EFI\CMPPREBOOT"
    if (Test-Path $dir) {
        if ($RemoveEspFiles) {
            Remove-Item -Recurse -Force $dir
            Remove-Item -Force "$($_.DriveLetter):\EFI\BOOT\BOOTX64.EFI" -ErrorAction SilentlyContinue
            Write-Host "  [-] Removed pre-boot files from USB $($_.DriveLetter):" -ForegroundColor Yellow
        } else {
            [System.IO.File]::WriteAllText((Join-Path $dir 'config.txt'), "version=1`nscope=all`ndevice=0x20c2`n", (New-Object System.Text.UTF8Encoding($false)))
            [System.IO.File]::WriteAllBytes((Join-Path $dir 'guard.state'), [byte[]]@(0x4C, 0x5F))
            Write-Host "  [!] Latched Safe Passthrough on USB $($_.DriveLetter):" -ForegroundColor Green
        }
    }
}

$Esps = Get-Partition -ErrorAction SilentlyContinue | Where-Object { $_.GptType -eq '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}' }
$UsedLetters = (Get-Volume | Where-Object { $_.DriveLetter }).DriveLetter
$TempLetter = ([char[]]([char]'S'..[char]'Z') | Where-Object { $_ -notin $UsedLetters } | Select-Object -First 1)
foreach ($esp in $Esps) {
    $added = $false; $letter = $esp.DriveLetter
    try {
        if (-not $letter -and $TempLetter) {
            Set-Partition -DiskNumber $esp.DiskNumber -PartitionNumber $esp.PartitionNumber -NewDriveLetter $TempLetter -ErrorAction SilentlyContinue
            $letter = $TempLetter; $added = $true; Start-Sleep -Milliseconds 400
        }
        if ($letter) {
            $dir = "${letter}:\EFI\CMPPREBOOT"
            if (Test-Path $dir) {
                if ($RemoveEspFiles) {
                    Remove-Item -Recurse -Force $dir
                    Write-Host "  [-] Removed $dir (Disk $($esp.DiskNumber) Part $($esp.PartitionNumber))" -ForegroundColor Yellow
                } else {
                    [System.IO.File]::WriteAllText((Join-Path $dir 'config.txt'), "version=1`nscope=all`ndevice=0x20c2`n", (New-Object System.Text.UTF8Encoding($false)))
                    [System.IO.File]::WriteAllBytes((Join-Path $dir 'guard.state'), [byte[]]@(0x4C, 0x5F))
                    Write-Host "  [!] Latched Safe Passthrough on Disk $($esp.DiskNumber) Part $($esp.PartitionNumber)" -ForegroundColor Green
                }
            }
        }
    } finally {
        if ($added) { Remove-PartitionAccessPath -DiskNumber $esp.DiskNumber -PartitionNumber $esp.PartitionNumber -AccessPath "${TempLetter}:\" -ErrorAction SilentlyContinue }
    }
}

Write-Host "=== [3/4] Reverting CMP 170HX Windows Registry Overrides ===" -ForegroundColor Cyan
$DisplayClassPath = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
Get-ChildItem $DisplayClassPath -ErrorAction SilentlyContinue |
    Where-Object { $_.PSChildName -match '^\d{4}$' } |
    ForEach-Object {
        $props = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue
        if ($props.MatchingDeviceId -and $props.MatchingDeviceId -match '(?i)ven_10de&dev_(20c2|2082)') {
            foreach ($name in @('EnableGpuFirmware', 'RmForceEnableGen2', 'RMPcieLinkSpeed')) {
                if ($null -ne (Get-ItemProperty $_.PSPath -Name $name -ErrorAction SilentlyContinue)) {
                    Remove-ItemProperty -Path $_.PSPath -Name $name -ErrorAction SilentlyContinue
                    Write-Host "  [-] Removed $name from Display Class key $($_.PSChildName)" -ForegroundColor Yellow
                }
            }
        }
    }

Write-Host "=== [4/4] Checking Custom UEFI Firmware Entries ===" -ForegroundColor Cyan
if ($RemoveBootEntry) {
    $fwText = (& bcdedit /enum firmware) -join "`n"
    $blocks = $fwText -split "(?m)(?=^identifier\s+)"
    foreach ($blk in $blocks) {
        if ($blk -match '(?m)^identifier\s+(\{[0-9a-fA-F\-]+\})' -and $blk -match 'CMP 170HX Pre-Boot Unlock') {
            $guid = $Matches[1]
            if ($guid -ne '{bootmgr}' -and $guid -ne '{fwbootmgr}') {
                & bcdedit /delete $guid | Out-Null
                Write-Host "  [-] Deleted custom UEFI firmware entry $guid" -ForegroundColor Yellow
            }
        }
    }
} else {
    Write-Host "  [=] Kept UEFI boot entries intact (pass -RemoveBootEntry to delete custom 'CMP 170HX Pre-Boot Unlock' entry)." -ForegroundColor Gray
}

Write-Host "`nEMERGENCY RECOVERY COMPLETE. Power off completely and cold-boot into stock Windows." -ForegroundColor Green
