#!/usr/bin/env bash
# Optional dual-boot helper: adds or removes a GRUB menu entry pointing to /EFI/CMPPREBOOT/CMPBOOT.EFI.
# Never modifies default Linux or stock Windows Boot Manager entries.
#
# Usage:
#   sudo ./scripts/linux/setup_grub.sh
#   sudo ./scripts/linux/setup_grub.sh --remove
set -euo pipefail

if [[ "${EUID}" -ne 0 ]]; then
    echo "Run with sudo: sudo $0" >&2
    exit 1
fi

CUSTOM_FILE="/etc/grub.d/40_custom"
MARK_BEGIN="# BEGIN CMP170HX-WIN-UEFI"
MARK_END="# END CMP170HX-WIN-UEFI"
ESP_MOUNT="/boot/efi"
EFI_REL="/EFI/CMPPREBOOT/CMPBOOT.EFI"

remove_block() {
    if [[ -f "${CUSTOM_FILE}" ]] && grep -qF "${MARK_BEGIN}" "${CUSTOM_FILE}"; then
        awk -v b="${MARK_BEGIN}" -v e="${MARK_END}" '
            $0 == b { skip=1; next }
            $0 == e { skip=0; next }
            !skip { print }
        ' "${CUSTOM_FILE}" > "${CUSTOM_FILE}.tmp"
        mv "${CUSTOM_FILE}.tmp" "${CUSTOM_FILE}"
        chmod 0755 "${CUSTOM_FILE}"
        echo "Removed CMP170HX-WIN-UEFI block from ${CUSTOM_FILE}"
    fi
}

refresh_grub() {
    if command -v update-grub >/dev/null 2>&1; then
        update-grub
    elif command -v grub-mkconfig >/dev/null 2>&1; then
        grub-mkconfig -o /boot/grub/grub.cfg
    elif command -v grub2-mkconfig >/dev/null 2>&1; then
        grub2-mkconfig -o /boot/grub2/grub.cfg
    else
        echo "WARNING: Could not find update-grub or grub-mkconfig; regenerate grub.cfg manually." >&2
    fi
}

if [[ "${1:-}" == "--remove" ]]; then
    remove_block
    refresh_grub
    echo "GRUB reverted cleanly."
    exit 0
fi

if [[ ! -f "${ESP_MOUNT}${EFI_REL}" ]]; then
    echo "WARNING: ${ESP_MOUNT}${EFI_REL} does not exist yet."
    echo "Copy CMPBOOT.EFI, boot.cfg, and config.txt into ${ESP_MOUNT}/EFI/CMPPREBOOT/ before rebooting."
fi

ESP_UUID="$(findmnt -no UUID "${ESP_MOUNT}" || true)"
if [[ -z "${ESP_UUID}" ]]; then
    echo "ERROR: Could not detect FAT32 UUID for ${ESP_MOUNT}" >&2
    exit 1
fi

cp -a "${CUSTOM_FILE}" "${CUSTOM_FILE}.bak.$(date +%Y%m%d-%H%M%S)"
remove_block

cat >> "${CUSTOM_FILE}" <<EOF
${MARK_BEGIN}
menuentry "Windows 11 (CMP 170HX Pre-Boot Unlock)" {
    insmod part_gpt
    insmod fat
    search --no-floppy --fs-uuid --set=root ${ESP_UUID}
    chainloader ${EFI_REL}
}
${MARK_END}
EOF

chmod 0755 "${CUSTOM_FILE}"
refresh_grub
echo "GRUB entry added for UUID=${ESP_UUID}. Revert anytime with: sudo $0 --remove"
