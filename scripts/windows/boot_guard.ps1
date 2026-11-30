<#
.SYNOPSIS
    Optional OS Crash-Loop Watchdog for headless / unattended Windows systems.

.DESCRIPTION
    When armed (-Enable):
      - Writes 'C0' to \EFI\CMPPREBOOT\guard.state on the ESP.
      - Each UEFI boot increments the OS counter ('0' -> '1' -> '2').
      - Registers a Windows SYSTEM startup Scheduled Task ('CMP170HX-BootGuard', 30s after boot)
        that verifies CMP 170HX PnP health (ConfigManagerErrorCode == 0) and resets the counter to '0'.
      - If Windows crashes/BSODs 2 times in a row before reaching user-mode, CMPBOOT.EFI automatically
        latches Safe Passthrough Mode ('L2') on the 3rd boot and boots stock Windows untouched!

.EXAMPLE
    .\boot_guard.ps1 -Status
    .\boot_guard.ps1 -Enable
    .\boot_guard.ps1 -Disable
#>
param(
    [switch]$Status,
    [switch]$Enable,
    [switch]$Disable,
    [switch]$Heartbeat
)

$ErrorActionPreference = 'Stop'
$TaskName = 'CMP170HX-BootGuard'

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Error "Administrator privileges are required. Re-run PowerShell as Administrator."
    exit 1
}

function Set-EspGuardBytes([byte]$UefiByte, [byte]$OsByte, [switch]$PreserveUefiLock) {
    $Esps = Get-Partition | Where-Object { $_.GptType -eq '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}' }
    $UsedLetters = (Get-Volume | Where-Object { $_.DriveLetter }).DriveLetter
    $TempLetter = ([char[]]([char]'S'..[char]'Z') | Where-Object { $_ -notin $UsedLetters } | Select-Object -First 1)
    $updated = 0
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
                $g = Join-Path $dir 'guard.state'
                $u = $UefiByte
                if ($PreserveUefiLock -and (Test-Path $g)) {
                    $cur = [System.IO.File]::ReadAllBytes($g)
                    if ($cur.Length -ge 1 -and $cur[0] -eq 0x4C) { $u = [byte]0x4C }
                }
                [System.IO.File]::WriteAllBytes($g, [byte[]]@($u, $OsByte))
                $updated++
            }
        } finally {
            if ($added) {
                Remove-PartitionAccessPath -DiskNumber $esp.DiskNumber -PartitionNumber $esp.PartitionNumber -AccessPath "${TempLetter}:\" -ErrorAction SilentlyContinue
            }
        }
    }
    return $updated
}

if ($Heartbeat) {
    $devs = Get-CimInstance Win32_PnPEntity -ErrorAction SilentlyContinue |
        Where-Object { $_.PNPDeviceID -match '(?i)VEN_10DE&DEV_(20C2|2082)' }
    if ($devs -and @($devs | Where-Object { $_.ConfigManagerErrorCode -ne 0 }).Count -eq 0) {
        [void](Set-EspGuardBytes -UefiByte 0x43 -OsByte 0x30 -PreserveUefiLock)
    }
    exit 0
}

if ($Enable) {
    $selfPath = (Resolve-Path $PSCommandPath).Path
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$selfPath`" -Heartbeat"
    $trigger = New-ScheduledTaskTrigger -AtStartup
    $trigger.Delay = 'PT30S'
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Force | Out-Null
    $n = Set-EspGuardBytes -UefiByte 0x43 -OsByte 0x30
    if ($n -eq 0) {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
        Write-Error "No \EFI\CMPPREBOOT found on any ESP. Run install_esp.ps1 first."
        exit 1
    }
    Write-Host "[+] OS Boot Watchdog ENABLED ($TaskName registered; guard.state='C0' on $n ESP(s))." -ForegroundColor Green
    exit 0
}

if ($Disable) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    [void](Set-EspGuardBytes -UefiByte 0x43 -OsByte 0x5F)
    Write-Host "[-] OS Boot Watchdog DISABLED ($TaskName removed; guard.state='C_')." -ForegroundColor Yellow
    exit 0
}

$task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
Write-Host "Scheduled Task '$TaskName': $(if ($task) { $task.State } else { 'Not registered' })" -ForegroundColor Cyan
& (Join-Path $PSScriptRoot 'switch_mode.ps1') -ReadLog:$false -ErrorAction SilentlyContinue | Out-Null
$Esps = Get-Partition | Where-Object { $_.GptType -eq '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}' }
$UsedLetters = (Get-Volume | Where-Object { $_.DriveLetter }).DriveLetter
$TempLetter = ([char[]]([char]'S'..[char]'Z') | Where-Object { $_ -notin $UsedLetters } | Select-Object -First 1)
foreach ($esp in $Esps) {
    $added = $false; $letter = $esp.DriveLetter
    try {
        if (-not $letter) {
            Set-Partition -DiskNumber $esp.DiskNumber -PartitionNumber $esp.PartitionNumber -NewDriveLetter $TempLetter
            $letter = $TempLetter; $added = $true; Start-Sleep -Milliseconds 400
        }
        $g = "${letter}:\EFI\CMPPREBOOT\guard.state"
        if (Test-Path $g) {
            $b = [System.IO.File]::ReadAllBytes($g)
            Write-Host ("ESP Disk {0} Part {1}: guard.state = '{2}'" -f $esp.DiskNumber, $esp.PartitionNumber, ([System.Text.Encoding]::ASCII.GetString($b))) -ForegroundColor Cyan
        }
    } finally {
        if ($added) { Remove-PartitionAccessPath -DiskNumber $esp.DiskNumber -PartitionNumber $esp.PartitionNumber -AccessPath "${TempLetter}:\" -ErrorAction SilentlyContinue }
    }
}
