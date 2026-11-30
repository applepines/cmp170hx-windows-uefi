#!/usr/bin/env bash
# Universal builder for the patched CMP 170HX UEFI Pre-Boot Unlocker (CMPBOOT.EFI).
# Works on native Linux, WSL2 (Ubuntu on Windows), Docker, or an Ubuntu Live USB.
#
# Usage:
#   ./scripts/linux/build_efi.sh [output_dir]
# Output:
#   <output_dir>/CMPBOOT.EFI  (default: ./build/CMPBOOT.EFI)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
PATCH_FILE="${REPO_ROOT}/patches/cmpunlock-efi-20c2-win-gen4.patch"
UPSTREAM_URL="https://github.com/lixiangwuxian/cmpunlock-efi.git"
UPSTREAM_COMMIT="82a2cc7d169d56e1c593d7d6edd87c34f98d4473"
OUT_DIR="${1:-${REPO_ROOT}/build}"
WORK_DIR="${TMPDIR:-/tmp}/cmpunlock-efi-build-$$"

cleanup() { rm -rf "${WORK_DIR}"; }
trap cleanup EXIT

if [[ ! -f "${PATCH_FILE}" ]]; then
    echo "ERROR: Patch file not found: ${PATCH_FILE}" >&2
    exit 1
fi

echo "=== [1/5] Checking build dependencies (git, gcc, make, python3, gnu-efi) ==="
for cmd in git gcc make python3; do
    if ! command -v "${cmd}" >/dev/null 2>&1; then
        echo "ERROR: Missing required tool '${cmd}'. Install: sudo apt install -y build-essential git python3 gnu-efi" >&2
        exit 1
    fi
done

EFI_INC="/usr/include/efi"
EFI_LIB=""
for candidate in /usr/lib /usr/lib64 /usr/lib/x86_64-linux-gnu; do
    if [[ -f "${candidate}/crt0-efi-x86_64.o" ]]; then
        EFI_LIB="${candidate}"
        break
    fi
done
if [[ ! -d "${EFI_INC}" || -z "${EFI_LIB}" ]]; then
    echo "ERROR: gnu-efi headers/libraries not found. Install: sudo apt install -y gnu-efi" >&2
    exit 1
fi
echo "Using EFI_INCLUDE=${EFI_INC}, EFI_LIBDIR=${EFI_LIB}"

echo "=== [2/5] Cloning upstream lixiangwuxian/cmpunlock-efi (${UPSTREAM_COMMIT:0:7}) ==="
git clone "${UPSTREAM_URL}" "${WORK_DIR}/cmpunlock-efi"
cd "${WORK_DIR}/cmpunlock-efi"
git checkout "${UPSTREAM_COMMIT}"

echo "=== [3/5] Applying 20C2 80 GiB + Cross-ESP Windows + OTP PCIe Gen4 patch ==="
git apply --check "${PATCH_FILE}"
git apply "${PATCH_FILE}"

echo "=== [4/5] Building CMPBOOT.EFI ==="
make -C efi all EFI_INCLUDE="${EFI_INC}" EFI_LIBDIR="${EFI_LIB}"

BUILT_EFI="${WORK_DIR}/cmpunlock-efi/efi/build/preboot/cmp-preboot.efi"
if [[ ! -f "${BUILT_EFI}" ]]; then
    echo "ERROR: Expected EFI artifact not found: ${BUILT_EFI}" >&2
    exit 1
fi

echo "=== [5/5] Exporting CMPBOOT.EFI ==="
mkdir -p "${OUT_DIR}"
cp -f "${BUILT_EFI}" "${OUT_DIR}/CMPBOOT.EFI"
ls -lh "${OUT_DIR}/CMPBOOT.EFI"
sha256sum "${OUT_DIR}/CMPBOOT.EFI"
echo ""
echo "Build complete! Copy ${OUT_DIR}/CMPBOOT.EFI to Windows and run install_usb.ps1 or install_esp.ps1."
