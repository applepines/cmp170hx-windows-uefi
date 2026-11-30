#!/usr/bin/env bash
# Universal builder for the patched CMP 170HX UEFI Pre-Boot Unlocker (CMPBOOT.EFI).
# Works on native Linux, WSL2 (Ubuntu on Windows), Docker, or an Ubuntu Live USB.
#
# Safety checks performed before producing CMPBOOT.EFI:
#   1. Verifies required toolchain & gnu-efi libraries
#   2. Pins exact upstream commit and validates patch with 'git apply --check'
#   3. Runs full offline C & Python unit test suite ('make -C efi test')
#   4. Validates PE32+ x86_64 EFI Application header ('MZ' / 0x8664 / subsystem 10)
#
# Usage:
#   ./scripts/linux/build_efi.sh [output_dir]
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

echo "=== [1/6] Checking build dependencies (git, gcc, ld, objcopy, make, python3, gnu-efi) ==="
for cmd in git gcc ld objcopy make python3; do
    if ! command -v "${cmd}" >/dev/null 2>&1; then
        echo "ERROR: Missing required tool '${cmd}'. Install: sudo apt install -y build-essential binutils git python3 gnu-efi" >&2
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

echo "=== [2/6] Cloning upstream lixiangwuxian/cmpunlock-efi (${UPSTREAM_COMMIT:0:7}) ==="
git clone "${UPSTREAM_URL}" "${WORK_DIR}/cmpunlock-efi"
cd "${WORK_DIR}/cmpunlock-efi"
git checkout "${UPSTREAM_COMMIT}"

echo "=== [3/6] Validating & applying patch ==="
git apply --check "${PATCH_FILE}"
git apply "${PATCH_FILE}"

echo "=== [4/6] Running offline unit & fault-injection test suite ==="
make -C efi test

echo "=== [5/6] Building CMPBOOT.EFI ==="
make -C efi all EFI_INCLUDE="${EFI_INC}" EFI_LIBDIR="${EFI_LIB}"

BUILT_EFI="${WORK_DIR}/cmpunlock-efi/efi/build/preboot/cmp-preboot.efi"
if [[ ! -f "${BUILT_EFI}" ]]; then
    echo "ERROR: Expected EFI artifact not found: ${BUILT_EFI}" >&2
    exit 1
fi

echo "=== [6/6] Validating PE32+ UEFI Application header & exporting ==="
python3 - "${BUILT_EFI}" <<'PY'
import struct, sys
data = open(sys.argv[1], "rb").read()
assert len(data) >= 65536, f"EFI binary unexpectedly small ({len(data)} bytes)"
assert data[:2] == b"MZ", "Missing MZ header"
pe_off = struct.unpack_from("<I", data, 0x3C)[0]
assert data[pe_off:pe_off+4] == b"PE\x00\x00", "Missing PE signature"
machine = struct.unpack_from("<H", data, pe_off + 4)[0]
assert machine == 0x8664, f"Unexpected PE machine 0x{machine:04x} (expected x86_64 0x8664)"
magic, = struct.unpack_from("<H", data, pe_off + 24)
assert magic == 0x20B, f"Unexpected optional header magic 0x{magic:04x} (expected PE32+ 0x20B)"
subsys, = struct.unpack_from("<H", data, pe_off + 24 + 68)
assert subsys == 10, f"Unexpected PE subsystem {subsys} (expected EFI_APPLICATION = 10)"
print(f"PE32+ EFI validation PASS ({len(data)} bytes, x86_64, subsystem=EFI_APPLICATION)")
PY

mkdir -p "${OUT_DIR}"
cp -f "${BUILT_EFI}" "${OUT_DIR}/CMPBOOT.EFI"
(cd "${OUT_DIR}" && sha256sum CMPBOOT.EFI > CMPBOOT.EFI.sha256)
ls -lh "${OUT_DIR}/CMPBOOT.EFI"
cat "${OUT_DIR}/CMPBOOT.EFI.sha256"
echo ""
echo "Build complete! Copy ${OUT_DIR}/CMPBOOT.EFI to Windows and run install_usb.ps1 or install_esp.ps1."
