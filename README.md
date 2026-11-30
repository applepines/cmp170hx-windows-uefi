# CMP 170HX Windows UEFI Pre-Boot Unlocker

Pre-boot UEFI unlock patch and Windows/Linux deployment toolkit for OTP-unlocked **NVIDIA CMP 170HX 8 GB (`10DE:20C2`)** cards on **stock, signed Windows 11 NVIDIA drivers** - **zero driver binary patches**, **zero Test Signing**, and **zero modification to `bootmgfw.efi`**.

- **Unlock scope:** **80 GiB HBM2e**, **full SM / full compute speed (up to 128 SM depending on die/OTP)**, and **PCIe Gen3 / Gen4**
- **Universal deployment:** Works on **Windows-only PCs** (FAT32 USB stick or Windows ESP) and **Linux + Windows dual-boot PCs** (GRUB)
- **Multi-GPU & slot-agnostic:** Automatically handles **1 to N cards** in **any PCIe slot, bus, or lane width (`x4` / `x8` / `x16`)**

---

## Requirements

- **Card:** OTP-unlocked CMP 170HX 8 GB (`10DE:20C2`)
  - Gen3 requires `0x820250 == 0` and `0x820580 == 0`
  - Gen4 additionally requires `0x82057c == 0` and `0x820520[25] == 0` (enforced before any Gen4 write)
  - *(10 GB `10DE:2082` cards are supported via upstream [`cmpunlock-efi`](https://github.com/lixiangwuxian/cmpunlock-efi) + [`170hx-rir-tool`](https://github.com/lixiangwuxian/170hx-rir-tool).)*
- **BIOS:** UEFI **Secure Boot OFF**
- **OS:** Stock signed Windows 11 NVIDIA driver with GSP firmware (`gsp_tu10x.bin` in DriverStore)
- **One-time build environment:** Any x86_64 Linux, **WSL2**, Docker, or Ubuntu Live USB with `gnu-efi` *(not needed at runtime)*

---

## Quick Start

### 1. Build `CMPBOOT.EFI` (Once - WSL2 / Linux / Docker)

```bash
sudo apt update && sudo apt install -y build-essential git python3 gnu-efi
./scripts/linux/build_efi.sh
# Output: ./build/CMPBOOT.EFI
```

### 2. Enable Windows GSP-RM & PCIe Gen4 (Admin PowerShell)

Auto-detects **all** installed CMP 170HX devices across any PCIe slot (leaves all other GPUs untouched):

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\windows\configure_registry.ps1 -Apply
```

Sets per-device `EnableGpuFirmware=1`, `RmForceEnableGen2=1`, `RMPcieLinkSpeed=0x15` (`-Revert` removes all three).

### 3. Deploy `CMPBOOT.EFI` (Pick One)

#### Option A: Windows-only via FAT32 USB stick (zero internal SSD edits)

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\windows\install_usb.ps1 -DriveLetter E -EfiPath .\build\CMPBOOT.EFI -Mode full-80g-gen3
```

#### Option B: Windows-only via Internal Windows ESP (separate optional UEFI boot entry)

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\windows\install_esp.ps1 -EfiPath .\build\CMPBOOT.EFI -Target windows -Mode full-80g-gen3 -AddBootEntry
```

#### Option C: Linux + Windows dual-boot (GRUB)

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\windows\install_esp.ps1 -EfiPath .\build\CMPBOOT.EFI -Target linux -Mode full-80g-gen3
```

```bash
sudo ./scripts/linux/setup_grub.sh
```

Reboot into **`Windows 11 (CMP 170HX Pre-Boot Unlock)`** (or your USB stick).

### 4. Verify & Switch to Gen4 (No Rebuild)

```powershell
# Verify all detected CMP 170HX cards (VRAM, SMs, TFLOPS, HBM/PCIe BW, 2-pattern full VRAM integrity)
python .\scripts\windows\verify_cmp170hx.py --vram-test

# Switch to PCIe Gen4 (add -UsbDrive E for USB installs), then Full Restart
powershell -ExecutionPolicy Bypass -File .\scripts\windows\switch_mode.ps1 -Mode full-80g-gen4

# Inspect pre-boot log from Windows
powershell -ExecutionPolicy Bypass -File .\scripts\windows\switch_mode.ps1 -ReadLog
```

Optional 300 W power limit (Admin terminal): `nvidia-smi -pl 300`

---

## Multi-GPU & Mixed Slots

- Default `scope=all` + `device=0x20c2` unlocks and trains **every** installed card independently, preserving each slot's native link width (`x4` / `x8` / `x16`).
- If a card fails PCIe training (e.g., Gen3-only slot with `pcie=0x4`), it rolls back cleanly without blocking remaining cards or Windows boot.
- For mixed Gen4/Gen3 rigs, set per-card overrides by ECID (from `probe.log`); see [`configs/config-multi-gpu-ecid-example.txt`](configs/config-multi-gpu-ecid-example.txt).

---

## Patch Overview (`patches/cmpunlock-efi-20c2-win-gen4.patch`)

Applied cleanly on top of [`lixiangwuxian/cmpunlock-efi`](https://github.com/lixiangwuxian/cmpunlock-efi) (`82a2cc7`):

- **`efi/config.c`, `efi/fuses.c`:** Enable `0x20C2` device matching.
- **`efi/booter.c`:** Read framebuffer size dynamically from `MMU_LMR (0x100ce0)` for SEC2 arena setup.
- **`efi/initialize.c`:** Program 80 GiB geometry (`FBPA_CFG1=0x02779000` broadcast + all 20 active FBPAs, `MMU_LMR=0x28b`) for `0x20C2`.
- **`efi/handoff.c`:** Cross-ESP fallback search across all UEFI `SimpleFileSystem` handles for `boot.cfg` `loader=` (enables USB -> NVMe and dual-disk chainloading).
- **`efi/main.c`, `efi/pcie.c`:** OTP (`DSOV=1`) Gen3/Gen4 support with `0x82057c`/`0x820520[25]` safety gates, E1 7-write Gen4 PHY init (single aligned 32-bit BAR0 stores, dual-end HASD, 1 s quiet window, upstream-first check), and upstream Root Port `Retrain Link` + clean HASD rollback.

---

## Caveats & Rollback

- Use **Full Restart** (disable Fast Startup / Hibernate); UEFI register state is volatile across cold power-off.
- Toggling **MIG** on Windows triggers FLR and resets volatile 80 GiB state until the next UEFI reboot.
- **Full rollback:** Unplug USB (or `install_esp.ps1 -Remove` + `setup_grub.sh --remove`) and run `configure_registry.ps1 -Revert`.

---

## References & Credits

- [`lixiangwuxian/cmpunlock-efi`](https://github.com/lixiangwuxian/cmpunlock-efi) - Upstream MIT UEFI pre-boot unlocker (`82a2cc7`)
- [`lixiangwuxian/170hx-rir-tool`](https://github.com/lixiangwuxian/170hx-rir-tool) - RIR / DSOV fuse unlock tool (10 GB `2082`)
- [`amoghmunikote/cmpunlocker`](https://github.com/amoghmunikote/cmpunlocker) - Original Linux `nvidia-open` CMP 170HX unlocker
- [`darkmaniac7/cmp170hx-10gb-pcie-gen4`](https://github.com/darkmaniac7/cmp170hx-10gb-pcie-gen4) - PCIe Gen4 research & RM speed helper
- [CMP Wiki - Main Page](https://cmp.wiki)
- [CMP Wiki - PCIe Gen4 on a Burned 8 GB Card](https://cmp.wiki/wiki/PCIe_Gen4_on_a_burned_8_GB_card)
- [CMP Wiki - PCIe Gen4 on the 10 GB Card (E1 Table & Pass Gates)](https://cmp.wiki/wiki/PCIe_Gen4_on_the_10_GB_card)
- [CMP Wiki - PCIe Gen3 on the 10 GB Card (RM Walk)](https://cmp.wiki/wiki/PCIe_Gen3_on_the_10_GB_card)
- [`NVIDIA/open-gpu-kernel-modules`](https://github.com/NVIDIA/open-gpu-kernel-modules) - GSP-RM & PCIe registry reference

## License & Legal Notice

- **This repository (`patches/`, `scripts/`, `configs/`, `README.md`):** Licensed under the **MIT License** - see [`LICENSE`](LICENSE).
- **Upstream base project ([`lixiangwuxian/cmpunlock-efi`](https://github.com/lixiangwuxian/cmpunlock-efi)):** Separately licensed under the **MIT License** and fetched directly from upstream at build time by `scripts/linux/build_efi.sh`.
- **No proprietary binaries redistributed:** This repository contains **no** NVIDIA firmware blobs, VBIOS images, or compiled driver binaries.
- **Trademarks & affiliation:** NVIDIA, CMP, and GeForce are trademarks of NVIDIA Corporation. This is an independent community project with no affiliation with or endorsement by NVIDIA.
- **No warranty:** Provided "AS IS" under the MIT License without warranty of any kind. Pre-boot UEFI and PCIe register configuration is performed strictly at your own risk.
