<#
.SYNOPSIS
    Prepares a removable FAT32 USB drive for Windows-only pre-boot unlocking (zero edits to internal SSDs).

.DESCRIPTION
    Copies the compiled CMPBOOT.EFI as \EFI\BOOT\BOOTX64.EFI and writes \EFI\CMPPREBOOT\{config.txt,boot.cfg}.
    Because the patched handoff logic scans all UEFI SimpleFileSystem volumes for \EFI\Microsoft\Boot\bootmgfw.efi,
    booting from this USB unlocks all installed CMP 170HX GPUs in any PCIe slot and seamlessly chainloads Windows.
    Unplugging the USB restores 100% stock boot immediately.

.EXAMPLE
    .\install_usb.ps1 -DriveLetter E -EfiPath .\CMPBOOT.EFI -Mode full-80g-gen3
    .\install_usb.ps1 -DriveLetter E -EfiPath .\CMPBOOT.EFI -Mode full-80g-gen4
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
if (-not (Test-Path $EfiPath)) {
    Write-Error "Compiled EFI binary not found at: $EfiPath"
    exit 1
}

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

Write-Host "[+] USB boot stick ready on ${letter}:" -ForegroundColor Green
Write-Host "    ${bootDir}\BOOTX64.EFI"
Write-Host "    ${cfgDir}\boot.cfg"
Write-Host "    ${cfgDir}\config.txt (mode='$Mode', device=$DeviceId)"
Write-Host "`nNext: Reboot, disable Secure Boot if enabled, and select this USB drive in your UEFI Boot Menu (F8/F11/F12)." -ForegroundColor Cyan
