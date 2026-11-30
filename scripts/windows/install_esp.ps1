<#
.SYNOPSIS
    Universal EFI System Partition (ESP) installer for Windows-only and Linux+Windows dual-boot systems.
    NEVER modifies or overwrites \EFI\Microsoft\Boot\bootmgfw.efi or existing OS bootloaders.

.DESCRIPTION
    Safety checks included:
      - Validates PE32+ x86_64 EFI_APPLICATION header before touching any ESP.
      - Warns if UEFI Secure Boot is still enabled.
      - Initializes \EFI\CMPPREBOOT\guard.state crash-loop sentinel cleanly.

.EXAMPLE
    .\install_esp.ps1 -EfiPath .\build\CMPBOOT.EFI -Target auto -Mode full-80g-gen3
    .\install_esp.ps1 -EfiPath .\build\CMPBOOT.EFI -Target windows -Mode full-80g-gen3 -AddBootEntry
    .\install_esp.ps1 -Remove
#>
param(
    [string]$EfiPath,

    [ValidateSet('auto', 'windows', 'linux')]
    [string]$Target = 'auto',

    [ValidateSet('ss-only', 'full-80g', 'full-80g-gen3', 'full-80g-gen4', 'off')]
    [string]$Mode = 'full-80g-gen3',

    [string]$DeviceId = '0x20c2',

    [switch]$AddBootEntry,
    [switch]$Remove
)

$ErrorActionPreference = 'Stop'

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Error "Administrator privileges are required to access the EFI System Partition. Re-run PowerShell as Administrator."
    exit 1
}

function Assert-ValidUefiApp([string]$Path) {
    if (-not $Path -or -not (Test-Path $Path)) { throw "Specify a valid compiled EFI binary with -EfiPath (e.g. -EfiPath .\build\CMPBOOT.EFI)." }
    $bytes = [System.IO.File]::ReadAllBytes((Resolve-Path $Path))
    if ($bytes.Length -lt 65536) { throw "SAFETY ABORT: $Path is too small ($($bytes.Length) bytes) to be a valid CMPBOOT.EFI." }
    if ($bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) { throw "SAFETY ABORT: $Path is missing MZ header." }
    $peOff = [BitConverter]::ToUInt32($bytes, 0x3C)
    if ($peOff + 96 -gt $bytes.Length -or $bytes[$peOff] -ne 0x50 -or $bytes[$peOff + 1] -ne 0x45) {
        throw "SAFETY ABORT: $Path is missing PE signature."
    }
    $machine = [BitConverter]::ToUInt16($bytes, $peOff + 4)
    $magic   = [BitConverter]::ToUInt16($bytes, $peOff + 24)
    $subsys  = [BitConverter]::ToUInt16($bytes, $peOff + 24 + 68)
    if ($machine -ne 0x8664 -or $magic -ne 0x020B -or $subsys -ne 10) {
        throw ("SAFETY ABORT: Invalid PE32+ EFI header (machine=0x{0:X4}, magic=0x{1:X4}, subsystem={2})." -f $machine, $magic, $subsys)
    }
}

if (-not $Remove) {
    Assert-ValidUefiApp $EfiPath
    try {
        if (Confirm-SecureBootUEFI -ErrorAction Stop) {
            Write-Warning "UEFI Secure Boot is currently ENABLED! Disable Secure Boot in BIOS before booting CMPBOOT.EFI."
        }
    } catch {}
}

$Esps = Get-Partition | Where-Object { $_.GptType -eq '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}' }
if (-not $Esps) {
    Write-Error "No GPT EFI System Partition found."
    exit 1
}

$UsedLetters = (Get-Volume | Where-Object { $_.DriveLetter }).DriveLetter
$TempLetter = ([char[]]([char]'S'..[char]'Z') | Where-Object { $_ -notin $UsedLetters } | Select-Object -First 1)
if (-not $TempLetter) {
    Write-Error "No free drive letter available in S..Z."
    exit 1
}

$LinuxDirs = @('EFI\ubuntu', 'EFI\debian', 'EFI\fedora', 'EFI\arch', 'EFI\systemd', 'EFI\opensuse', 'EFI\grub')

$Inspected = @()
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
        $root = "${letter}:\"
        $hasWin = Test-Path (Join-Path $root 'EFI\Microsoft\Boot\bootmgfw.efi')
        $hasLin = $false
        foreach ($ld in $LinuxDirs) {
            if (Test-Path (Join-Path $root $ld)) { $hasLin = $true; break }
        }
        $hasCmp = Test-Path (Join-Path $root 'EFI\CMPPREBOOT')
        $Inspected += [pscustomobject]@{
            Partition = $esp
            HasWin    = $hasWin
            HasLin    = $hasLin
            HasCmp    = $hasCmp
        }
    } finally {
        if ($added) {
            Remove-PartitionAccessPath -DiskNumber $esp.DiskNumber -PartitionNumber $esp.PartitionNumber -AccessPath "${TempLetter}:\" -ErrorAction SilentlyContinue
        }
    }
}

if ($Remove) {
    foreach ($item in $Inspected) {
        if (-not $item.HasCmp) { continue }
        $esp = $item.Partition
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
            Remove-Item -Recurse -Force $dir
            Write-Host "[-] Removed $dir (Disk $($esp.DiskNumber) Part $($esp.PartitionNumber))" -ForegroundColor Yellow
        } finally {
            if ($added) {
                Remove-PartitionAccessPath -DiskNumber $esp.DiskNumber -PartitionNumber $esp.PartitionNumber -AccessPath "${TempLetter}:\" -ErrorAction SilentlyContinue
            }
        }
    }
    Write-Host "Done. Stock Windows Boot Manager (\EFI\Microsoft\Boot\bootmgfw.efi) was NOT modified." -ForegroundColor Green
    exit 0
}

$Chosen = switch ($Target) {
    'linux'   { $Inspected | Where-Object { $_.HasLin } | Select-Object -First 1 }
    'windows' { $Inspected | Where-Object { $_.HasWin } | Select-Object -First 1 }
    'auto'    {
        $c = $Inspected | Where-Object { $_.HasLin } | Select-Object -First 1
        if (-not $c) { $c = $Inspected | Where-Object { $_.HasWin } | Select-Object -First 1 }
        $c
    }
}

if (-not $Chosen) {
    Write-Error "Could not find an ESP matching -Target '$Target'."
    exit 1
}

$esp = $Chosen.Partition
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
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    Copy-Item -Force $EfiPath (Join-Path $dir 'CMPBOOT.EFI')

    $bootCfg = "loader=\EFI\Microsoft\Boot\bootmgfw.efi`n"
    [System.IO.File]::WriteAllText((Join-Path $dir 'boot.cfg'), $bootCfg, (New-Object System.Text.UTF8Encoding($false)))

    $cfgBody = switch ($Mode) {
        'ss-only'       { "version=1`nscope=all`ndevice=$DeviceId`ninitialize=0x2`n" }
        'full-80g'      { "version=1`nscope=all`ndevice=$DeviceId`ninitialize=0x1`n" }
        'full-80g-gen3' { "version=1`nscope=all`ndevice=$DeviceId`ninitialize=0x1`npcie=0x3`n" }
        'full-80g-gen4' { "version=1`nscope=all`ndevice=$DeviceId`ninitialize=0x1`npcie=0x4`n" }
        'off'           { "version=1`nscope=all`ndevice=$DeviceId`n" }
    }
    [System.IO.File]::WriteAllText((Join-Path $dir 'config.txt'), $cfgBody, (New-Object System.Text.UTF8Encoding($false)))

    $guardPath = Join-Path $dir 'guard.state'
    $osByte = [byte]0x5F # '_'
    if (Test-Path $guardPath) {
        $old = [System.IO.File]::ReadAllBytes($guardPath)
        if ($old.Length -ge 2 -and $old[1] -ge 0x30 -and $old[1] -le 0x39) { $osByte = [byte]0x30 }
    }
    [System.IO.File]::WriteAllBytes($guardPath, [byte[]]@(0x43, $osByte))

    Write-Host "[+] Installed to Disk $($esp.DiskNumber) Partition $($esp.PartitionNumber) -> \EFI\CMPPREBOOT\ (PE32+ EFI verified)" -ForegroundColor Green
    Write-Host "    CMPBOOT.EFI, boot.cfg, config.txt (mode='$Mode', device=$DeviceId), guard.state"

    if ($AddBootEntry) {
        $copyOut = & bcdedit /copy '{bootmgr}' /d 'Windows 11 (CMP 170HX Pre-Boot Unlock)'
        Write-Host $copyOut
        if ($copyOut -match '(\{[0-9a-fA-F\-]+\})') {
            $newGuid = $Matches[1]
            & bcdedit /set $newGuid device "partition=${letter}:" | Out-Null
            & bcdedit /set $newGuid path '\EFI\CMPPREBOOT\CMPBOOT.EFI' | Out-Null
            Write-Host "[+] Created optional UEFI firmware entry $newGuid (stock Windows Boot Manager left untouched as default)." -ForegroundColor Green
            Write-Host "    Select 'Windows 11 (CMP 170HX Pre-Boot Unlock)' in your BIOS boot menu to test first." -ForegroundColor Cyan
        } else {
            Write-Warning "Could not parse GUID from bcdedit /copy output; add the UEFI boot entry manually."
        }
    }
} finally {
    if ($added) {
        Remove-PartitionAccessPath -DiskNumber $esp.DiskNumber -PartitionNumber $esp.PartitionNumber -AccessPath "${TempLetter}:\" -ErrorAction SilentlyContinue
    }
}

Write-Host "`nDone. Stock \EFI\Microsoft\Boot\bootmgfw.efi was NOT modified." -ForegroundColor Green
