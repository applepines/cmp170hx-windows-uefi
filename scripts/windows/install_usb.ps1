<#
.SYNOPSIS
    Prepares a removable FAT32 USB drive for Windows-only pre-boot unlocking (zero edits to internal SSDs).
    Validates PE32+ x86_64 EFI Application headers and checks Secure Boot status before writing.

.EXAMPLE
    .\install_usb.ps1 -DriveLetter E -EfiPath .\build\CMPBOOT.EFI -Mode full-80g-gen3
#>
param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^[A-Za-z]:?$')]
    [string]$DriveLetter,

    [Parameter(Mandatory = $true)]
    [string]$EfiPath,

    [ValidateSet('ss-only', 'full-80g', 'full-80g-gen3', 'full-80g-gen4', 'off')]
    [string]$Mode = 'full-80g-gen3',

    [string]$DeviceId = '0x20c2'
)

$ErrorActionPreference = 'Stop'

function Assert-ValidUefiApp([string]$Path) {
    if (-not (Test-Path $Path)) { throw "Compiled EFI binary not found at: $Path" }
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

Assert-ValidUefiApp $EfiPath

$letter = $DriveLetter.TrimEnd(':').ToUpper()
$vol = Get-Volume -DriveLetter $letter -ErrorAction Stop

if ($vol.DriveType -ne 'Removable') {
    Write-Error "Drive ${letter}: is type '$($vol.DriveType)', not 'Removable'. Refusing to write to a non-USB drive."
    exit 1
}
if ($vol.FileSystem -notmatch '^FAT') {
    Write-Error "Drive ${letter}: is formatted as '$($vol.FileSystem)'. UEFI boot requires FAT32."
    exit 1
}

try {
    if (Confirm-SecureBootUEFI -ErrorAction Stop) {
        Write-Warning "UEFI Secure Boot is currently ENABLED! Disable Secure Boot in BIOS before booting from this USB stick."
    }
} catch {}

$root = "${letter}:\"
$bootDir = Join-Path $root 'EFI\BOOT'
$cfgDir  = Join-Path $root 'EFI\CMPPREBOOT'

New-Item -ItemType Directory -Force -Path $bootDir, $cfgDir | Out-Null
Copy-Item -Force $EfiPath (Join-Path $bootDir 'BOOTX64.EFI')
Copy-Item -Force $EfiPath (Join-Path $cfgDir  'CMPBOOT.EFI')

$bootCfg = "loader=\EFI\Microsoft\Boot\bootmgfw.efi`n"
[System.IO.File]::WriteAllText((Join-Path $cfgDir 'boot.cfg'), $bootCfg, (New-Object System.Text.UTF8Encoding($false)))

$cfgBody = switch ($Mode) {
    'ss-only'       { "version=1`nscope=all`ndevice=$DeviceId`ninitialize=0x2`n" }
    'full-80g'      { "version=1`nscope=all`ndevice=$DeviceId`ninitialize=0x1`n" }
    'full-80g-gen3' { "version=1`nscope=all`ndevice=$DeviceId`ninitialize=0x1`npcie=0x3`n" }
    'full-80g-gen4' { "version=1`nscope=all`ndevice=$DeviceId`ninitialize=0x1`npcie=0x4`n" }
    'off'           { "version=1`nscope=all`ndevice=$DeviceId`n" }
}
[System.IO.File]::WriteAllText((Join-Path $cfgDir 'config.txt'), $cfgBody, (New-Object System.Text.UTF8Encoding($false)))
[System.IO.File]::WriteAllBytes((Join-Path $cfgDir 'guard.state'), [byte[]]@(0x43, 0x5F))

Write-Host "[+] USB boot stick ready on ${letter}: (PE32+ EFI verified)" -ForegroundColor Green
Write-Host "    ${bootDir}\BOOTX64.EFI"
Write-Host "    ${cfgDir}\boot.cfg, config.txt (mode='$Mode'), guard.state ('C_')"
Write-Host "`nAt boot: press [ESC] or [S] anytime during the 1.2s banner to skip GPU unlock, or simply unplug the USB stick." -ForegroundColor Cyan
