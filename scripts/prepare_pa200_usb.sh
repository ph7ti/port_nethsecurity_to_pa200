#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# Prepare a USB flash drive for the Palo Alto Networks PA-200 in one of 3 modes:
#   1. upgrade   — Plug-and-Provision auto-upgrade stick (for PA-200 already running NethSecurity)
#   2. installer — Release media for the No-Chassis-Open TFTP+USB RAM Installer (pa200-install)
#   3. rootfs    — Hybrid USB RootFS drive (kernel stays on SSD /dev/sda1, rootfs runs on USB)
#
# Usage:
#   sudo ./scripts/prepare_pa200_usb.sh /dev/sdX <upgrade|installer|rootfs> [--clean] [--binaries-dir DIR]

set -euo pipefail

PROJ_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BIN_DIR="$PROJ_DIR/release"
DEV=""
MODE=""
CLEAN_UPGRADE=0

usage() {
  cat <<'EOF'
Usage: sudo ./scripts/prepare_pa200_usb.sh /dev/sdX <upgrade|installer|rootfs> [options]

Modes:
  upgrade     Format USB as FAT32 and copy *ext4-sysupgrade.tar.gz + SHA256SUMS +
              PA200-AUTO-UPGRADE marker (automatic SHA256-verified upgrade when plugged in).
              Pass --clean to use PA200-AUTO-UPGRADE-CLEAN (sysupgrade -n, resets config).
  installer   Format USB as ext4 (supports >4 GB PAN-OS SSD backups!) and copy
              vmlinux.elf + rootfs.tar.gz + SHA256SUMS for the RAM installer (pa200-install).
  rootfs      Format USB as ext4 and extract NethSecurity rootfs for hybrid USB-root boot
              (prints the exact PARTUUID command for flash_pa200_ssd.sh --root).

Options:
  --clean               (upgrade mode) Reset configuration on upgrade (sysupgrade -n)
  --binaries-dir <dir>  Directory containing PA-200 release files (default: ./release)
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --clean) CLEAN_UPGRADE=1 ;;
    --binaries-dir) shift; BIN_DIR="${1:-}" ;;
    --binaries-dir=*) BIN_DIR="${1#--binaries-dir=}" ;;
    -h|--help) usage; exit 0 ;;
    *)
      if [[ -z "$DEV" ]]; then
        DEV="$1"
      elif [[ -z "$MODE" ]]; then
        MODE="$1"
      else
        echo "ERROR: Unexpected argument: $1"; usage; exit 1
      fi
      ;;
  esac
  shift
done

if [[ $EUID -ne 0 ]]; then
  echo "ERROR: Run as root (use sudo)."; usage; exit 1
fi
if [[ -z "$DEV" || ! -b "$DEV" || -z "$MODE" ]]; then
  usage; exit 1
fi
if [[ "$(lsblk -no TYPE "$DEV" | head -n 1)" != "disk" ]]; then
  echo "ERROR: $DEV is not a whole disk device (pass /dev/sdb, not /dev/sdb1)."; exit 1
fi

ROOT_SRC="$(findmnt -no SOURCE / || true)"
ROOT_DISK="$(lsblk -no PKNAME "$ROOT_SRC" 2>/dev/null | head -n 1 || true)"
if [[ -n "$ROOT_DISK" && "$DEV" == "/dev/$ROOT_DISK" ]]; then
  echo "ERROR: Refusing to wipe $DEV because it hosts your active Linux root (/)."; exit 1
fi

SYSUPG="$(find "$BIN_DIR" -maxdepth 1 -name '*paloalto_pa200-ext4-sysupgrade.tar.gz' | head -n 1 || true)"
KERNEL="$(find "$BIN_DIR" -maxdepth 1 -name '*paloalto_pa200-vmlinux.elf' | head -n 1 || true)"
ROOTFS="$(find "$BIN_DIR" -maxdepth 1 -name '*paloalto_pa200-rootfs.tar.gz' | head -n 1 || true)"
SUMS="$BIN_DIR/SHA256SUMS"

case "$MODE" in
  upgrade)
    [[ -f "$SYSUPG" && -f "$SUMS" ]] || { echo "ERROR: Missing sysupgrade.tar.gz or SHA256SUMS in $BIN_DIR"; exit 1; }
    ;;
  installer)
    [[ -f "$KERNEL" && -f "$ROOTFS" && -f "$SUMS" ]] || { echo "ERROR: Missing vmlinux.elf, rootfs.tar.gz, or SHA256SUMS in $BIN_DIR"; exit 1; }
    ;;
  rootfs)
    [[ -f "$ROOTFS" ]] || { echo "ERROR: Missing rootfs.tar.gz in $BIN_DIR"; exit 1; }
    ;;
  *)
    echo "ERROR: Invalid mode '$MODE'. Use upgrade, installer, or rootfs."; exit 1
    ;;
esac

echo "=== Target USB Device Inspection: $DEV (mode=$MODE) ==="
lsblk -o NAME,SIZE,FSTYPE,LABEL,MODEL,MOUNTPOINTS "$DEV"
echo ""
echo "WARNING: ALL DATA ON $DEV WILL BE PERMANENTLY ERASED!"
read -rp "Type 'YES-USB' to continue: " CONFIRM
[[ "$CONFIRM" == "YES-USB" ]] || { echo "Aborted."; exit 1; }

for p in "${DEV}"?*; do
  [[ -b "$p" ]] && umount "$p" 2>/dev/null || true
done

PART_SEP=""
[[ "$DEV" =~ [0-9]$ ]] && PART_SEP="p"
PART1="${DEV}${PART_SEP}1"

MNT="$(mktemp -d /tmp/pa200_usb_prep.XXXXXX)"
cleanup() {
  umount "$MNT" 2>/dev/null || true
  rmdir "$MNT" 2>/dev/null || true
}
trap cleanup EXIT

if [[ "$MODE" == "upgrade" ]]; then
  sfdisk --wipe always "$DEV" <<'EOF'
label: dos
type=c, bootable
EOF
  partprobe "$DEV"; udevadm settle; sleep 1
  if command -v mkfs.vfat >/dev/null 2>&1; then
    mkfs.vfat -F 32 -n PA200UPG "$PART1"
  else
    mkfs.ext4 -F -L PA200UPG "$PART1"
  fi
  mount "$PART1" "$MNT"
  cp "$SYSUPG" "$SUMS" "$MNT/"
  if [[ "$CLEAN_UPGRADE" -eq 1 ]]; then
    touch "$MNT/PA200-AUTO-UPGRADE-CLEAN"
    MARKER="PA200-AUTO-UPGRADE-CLEAN (clean install, resets config)"
  else
    touch "$MNT/PA200-AUTO-UPGRADE"
    MARKER="PA200-AUTO-UPGRADE (preserves config)"
  fi
  sync
  ls -lh "$MNT"
  cleanup; trap - EXIT
  echo ""
  echo "SUCCESS! Plug this USB drive into the front USB port of a running PA-200 NethSecurity unit."
  echo "  Trigger marker : $MARKER"
  echo "  Safety         : SHA256 + gzip + sysupgrade -T verified automatically before flashing;"
  echo "                   marker is renamed to *.DONE before reboot to prevent upgrade loops."
elif [[ "$MODE" == "installer" ]]; then
  sfdisk --wipe always "$DEV" <<'EOF'
label: dos
type=83
EOF
  partprobe "$DEV"; udevadm settle; sleep 1
  mkfs.ext4 -F -L PA200INST "$PART1"
  mount "$PART1" "$MNT"
  cp "$KERNEL" "$ROOTFS" "$SUMS" "$MNT/"
  sync
  ls -lh "$MNT"
  cleanup; trap - EXIT
  echo ""
  echo "SUCCESS! USB installer media ready for No-Chassis-Open TFTP+USB installation."
  echo "  1. Plug this USB drive into the front USB port of the PA-200."
  echo "  2. In U-Boot console, boot the RAM installer via TFTP:"
  echo "       tftpboot 0x20000000 nethsecurity-8.8.1-octeon-generic-paloalto_pa200-installer-initramfs.elf"
  echo "       bootoctlinux 0x20000000"
  echo "  3. Run:  pa200-install"
elif [[ "$MODE" == "rootfs" ]]; then
  sfdisk --wipe always "$DEV" <<'EOF'
label: dos
type=83
EOF
  partprobe "$DEV"; udevadm settle; sleep 1
  mkfs.ext4 -F -L pa200-usbroot "$PART1"
  mount "$PART1" "$MNT"
  tar -xzpf "$ROOTFS" -C "$MNT"
  mkdir -p "$MNT/boot"
  [[ -e "$MNT/sbin/init_single_core" ]] || ln -s /sbin/init "$MNT/sbin/init_single_core"
  sync
  PARTUUID="$(blkid -s PARTUUID -o value "$PART1")"
  df -h "$MNT"
  cleanup; trap - EXIT
  echo ""
  echo "SUCCESS! Hybrid USB RootFS prepared on $PART1 (PARTUUID=${PARTUUID})."
  echo "To boot this USB RootFS using the kernel on the internal SSD (/dev/sda1):"
  echo "  sudo ./scripts/flash_pa200_ssd.sh /dev/sdX --ram auto --root PARTUUID=${PARTUUID}"
fi
