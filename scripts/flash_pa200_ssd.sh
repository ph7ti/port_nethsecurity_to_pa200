#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# Prepare and flash a SATA SSD for the Palo Alto Networks PA-200 with
# NethSecurity 8.8.1 (OpenWrt 25.12.5).
#
# Zero-brick partition layout (does NOT touch the stock 8 MiB U-Boot NOR flash):
#   Partition 1 (/dev/sdX1): 128 MiB classic ext3 (128B inodes, no extents/64bit/metadata_csum)
#                            Holds /boot/vmlinux.oct2-mp loaded automatically by U-Boot ide 2:1
#   Partition 2 (/dev/sdX2): Remaining space (ext4)
#                            Full writable NethSecurity root filesystem (/)
#
# Usage:
#   sudo ./scripts/flash_pa200_ssd.sh /dev/sdX [binaries_dir] [--ram auto|4|8|<MB>] [--root /dev/sda2|PARTUUID=...]

set -euo pipefail

PROJ_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DEFAULT_RELEASE_DIR="$PROJ_DIR/release"
DEFAULT_BUILD_DIR="$PROJ_DIR/work/openwrt/bin/targets/octeon/generic"

DEV=""
BIN_DIR=""
RAM_ARG=""
ROOT_DEV="/dev/sda2"

usage() {
  echo "Usage: sudo $0 /dev/sdX [binaries_dir] [--ram auto|4|8|<MB>] [--root <dev>]"
  echo ""
  echo "Options:"
  echo "  --ram <value>   Installed RAM on the PA-200: auto (default, mem=0 — all RAM"
  echo "                  reported by U-Boot), 4 (4096M), 8 (8192M), or custom MB"
  echo "  --root <dev>    Kernel root= device (default: /dev/sda2; use PARTUUID=... or"
  echo "                  /dev/sdb1 for hybrid Kernel-on-SSD + RootFS-on-USB boot)"
  echo ""
  echo "Examples:"
  echo "  sudo $0 /dev/sdb                  # Interactive RAM prompt (default: auto)"
  echo "  sudo $0 /dev/sdb --ram auto       # Auto-detect 4 GB or 8 GB RAM"
  echo "  sudo $0 /dev/sdb --ram 4          # Force 4 GB"
  echo "  sudo $0 /dev/sdb --ram 8          # Force 8 GB"
  echo "  sudo $0 /dev/sdb --ram auto --root PARTUUID=xxxx-01  # Hybrid USB RootFS"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --ram)
      shift
      RAM_ARG="${1:-}"
      [[ -z "$RAM_ARG" ]] && { echo "ERROR: --ram requires a value."; exit 1; }
      ;;
    --ram=*)
      RAM_ARG="${1#--ram=}"
      ;;
    --root)
      shift
      ROOT_DEV="${1:-}"
      [[ -z "$ROOT_DEV" ]] && { echo "ERROR: --root requires a value."; exit 1; }
      ;;
    --root=*)
      ROOT_DEV="${1#--root=}"
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      if [[ -z "$DEV" ]]; then
        DEV="$1"
      elif [[ -z "$BIN_DIR" ]]; then
        BIN_DIR="$1"
      else
        echo "ERROR: Unexpected argument: $1"
        usage
        exit 1
      fi
      ;;
  esac
  shift
done

if [[ -z "$BIN_DIR" ]]; then
  if ls "$DEFAULT_RELEASE_DIR"/*paloalto_pa200-vmlinux.elf >/dev/null 2>&1; then
    BIN_DIR="$DEFAULT_RELEASE_DIR"
  else
    BIN_DIR="$DEFAULT_BUILD_DIR"
  fi
fi

KERNEL_ELF="$(find "$BIN_DIR" -maxdepth 1 -name '*paloalto_pa200-vmlinux.elf' | head -n 1 || true)"
INITRAMFS_ELF="$(find "$BIN_DIR" -maxdepth 1 -name '*paloalto_pa200-initramfs-kernel.bin' | head -n 1 || true)"
ROOTFS_TGZ="$(find "$BIN_DIR" -maxdepth 1 -name '*paloalto_pa200-rootfs.tar.gz' | head -n 1 || true)"

if [[ $EUID -ne 0 ]]; then
  echo "ERROR: This script must be run as root (use sudo)."
  usage
  exit 1
fi

if [[ -z "$DEV" || ! -b "$DEV" ]]; then
  echo "ERROR: Please specify a valid target block device (e.g., /dev/sdb)."
  echo ""
  lsblk -o NAME,SIZE,FSTYPE,LABEL,MODEL,MOUNTPOINTS
  exit 1
fi

if [[ "$(lsblk -no TYPE "$DEV" | head -n 1)" != "disk" ]]; then
  echo "ERROR: $DEV is not a whole disk device. Pass the disk (e.g., /dev/sdb), not a partition."
  exit 1
fi

ROOT_SRC="$(findmnt -no SOURCE / || true)"
ROOT_DISK="$(lsblk -no PKNAME "$ROOT_SRC" 2>/dev/null | head -n 1 || true)"
if [[ -n "$ROOT_DISK" && "$DEV" == "/dev/$ROOT_DISK" ]]; then
  echo "ERROR: Refusing to flash $DEV because it hosts your active root filesystem (/)."
  exit 1
fi

if [[ -z "$KERNEL_ELF" || ! -f "$KERNEL_ELF" || -z "$ROOTFS_TGZ" || ! -f "$ROOTFS_TGZ" ]]; then
  echo "ERROR: Required NethSecurity PA-200 binaries not found in $BIN_DIR."
  echo "Run ./scripts/build_nethsec_pa200.sh (or make build) first."
  exit 1
fi

resolve_ram_param() {
  local raw="${1,,}"
  case "$raw" in
    ""|"1"|"auto"|"0")
      RAM_DESC="Auto-detect (all RAM reported by U-Boot, mem=0)"
      MEM_PARAM="mem=0"
      ;;
    "2"|"4"|"4g"|"4gb"|"4096"|"4096m")
      RAM_DESC="4 GB (mem=4096M)"
      MEM_PARAM="mem=4096M"
      ;;
    "3"|"8"|"8g"|"8gb"|"8192"|"8192m")
      RAM_DESC="8 GB (mem=8192M)"
      MEM_PARAM="mem=8192M"
      ;;
    *)
      if [[ "$raw" =~ ^([0-9]+)m?$ ]] && (( BASH_REMATCH[1] >= 256 && BASH_REMATCH[1] <= 32768 )); then
        RAM_DESC="${BASH_REMATCH[1]} MB (mem=${BASH_REMATCH[1]}M)"
        MEM_PARAM="mem=${BASH_REMATCH[1]}M"
      else
        echo "ERROR: Invalid RAM value '$1'. Use auto, 4, 8, or a value in MB between 256 and 32768."
        exit 1
      fi
      ;;
  esac
}

patch_elf_cmdline() {
  local elf_file="$1"
  local new_cmdline="$2"
  python3 - "$elf_file" "$new_cmdline" <<'PYEOF'
import sys

path = sys.argv[1]
cmdline = sys.argv[2].encode("ascii")
marker = b"CMDLINE:"
slot_size = 0x400

if len(cmdline) >= slot_size:
    raise SystemExit(f"ERROR: cmdline too long ({len(cmdline)} >= {slot_size})")

with open(path, "r+b") as f:
    data = f.read()
    idx = data.find(marker)
    if idx < 0:
        raise SystemExit(f"ERROR: CMDLINE: marker not found in {path}")
    start = idx + len(marker)
    f.seek(start)
    f.write(cmdline + b"\x00" * (slot_size - len(cmdline)))
PYEOF
}

if [[ -z "$RAM_ARG" ]]; then
  echo "=== PA-200 RAM Configuration ==="
  echo "  [1] Auto-detect (all RAM detected by U-Boot — 4 GB or 8 GB) [default]"
  echo "  [2] 4 GB (stock PA-200)"
  echo "  [3] 8 GB (upgraded with 2x 4 GB DDR3 DIMMs)"
  echo "  Or enter a custom size in MB (e.g., 2048, 4096, 8192)"
  read -rp "Select RAM option [default: 1 (auto)]: " RAM_ARG || RAM_ARG=""
fi

resolve_ram_param "$RAM_ARG"
KERNEL_CMDLINE="-console=ttyS0,9600n8 root=${ROOT_DEV} rootfstype=ext4,ext3,ext2 rootwait ${MEM_PARAM}"

echo ""
echo "=== Target Device Inspection: $DEV ==="
lsblk -o NAME,SIZE,FSTYPE,LABEL,MODEL,MOUNTPOINTS "$DEV"
echo ""
echo "Source binaries directory : $BIN_DIR"
echo "  Kernel ELF              : $(basename "$KERNEL_ELF")"
echo "  RootFS TAR              : $(basename "$ROOTFS_TGZ")"
echo "  RAM Setting             : $RAM_DESC"
echo "  Patched Kernel Cmdline  : $KERNEL_CMDLINE"
echo ""
echo "WARNING: ALL DATA ON $DEV WILL BE PERMANENTLY ERASED!"
echo "Double-check that $DEV is your target PA-200 SATA SSD (and NOT your PC disk or original PAN-OS backup)."
read -rp "Type 'YES-PA200' to continue: " CONFIRM
if [[ "$CONFIRM" != "YES-PA200" ]]; then
  echo "Aborted by user."
  exit 1
fi

for part in "${DEV}"?*; do
  [[ -b "$part" ]] && umount "$part" 2>/dev/null || true
done

echo ""
echo "=== [1/4] Creating MBR (DOS) partition table ==="
sfdisk --wipe always "$DEV" <<'EOF'
label: dos
start=2048, size=262144, type=83, bootable
type=83
EOF

partprobe "$DEV"
udevadm settle
sleep 1

PART_SEP=""
[[ "$DEV" =~ [0-9]$ ]] && PART_SEP="p"
PART1="${DEV}${PART_SEP}1"
PART2="${DEV}${PART_SEP}2"

echo ""
echo "=== [2/4] Formatting partitions ==="
mkfs.ext3 -F -b 4096 -I 128 -O ^extent,^64bit,^metadata_csum -L boot "$PART1"
mkfs.ext4 -F -L nethsecurity "$PART2"

echo ""
echo "=== [3/4] Writing kernel to $PART1 and NethSecurity rootfs to $PART2 ==="
MNT_BOOT="$(mktemp -d /tmp/pa200_boot.XXXXXX)"
MNT_ROOT="$(mktemp -d /tmp/pa200_root.XXXXXX)"
cleanup() {
  umount "$MNT_BOOT" 2>/dev/null || true
  umount "$MNT_ROOT" 2>/dev/null || true
  rmdir "$MNT_BOOT" "$MNT_ROOT" 2>/dev/null || true
}
trap cleanup EXIT

mount "$PART1" "$MNT_BOOT"
mkdir -p "$MNT_BOOT/boot"
cp "$KERNEL_ELF" "$MNT_BOOT/boot/vmlinux.oct2-mp"
patch_elf_cmdline "$MNT_BOOT/boot/vmlinux.oct2-mp" "$KERNEL_CMDLINE"
chmod 755 "$MNT_BOOT/boot/vmlinux.oct2-mp"

if [[ -n "$INITRAMFS_ELF" && -f "$INITRAMFS_ELF" ]]; then
  INITRAMFS_BYTES="$(stat -c%s "$INITRAMFS_ELF")"
  BOOT_AVAIL_BYTES="$(df -B1 --output=avail "$MNT_BOOT" | tail -n 1 | tr -d ' ')"
  if (( INITRAMFS_BYTES + 16777216 < BOOT_AVAIL_BYTES )); then
    cp "$INITRAMFS_ELF" "$MNT_BOOT/boot/vmlinux-initramfs.elf"
    patch_elf_cmdline "$MNT_BOOT/boot/vmlinux-initramfs.elf" "$KERNEL_CMDLINE"
    chmod 755 "$MNT_BOOT/boot/vmlinux-initramfs.elf"
  else
    echo "INFO: Skipping optional initramfs image ($(numfmt --to=iec "$INITRAMFS_BYTES")) — exceeds 128 MiB ext3 /boot partition; normal boot uses /boot/vmlinux.oct2-mp + /dev/sda2."
  fi
fi

mount "$PART2" "$MNT_ROOT"
tar -xzpf "$ROOTFS_TGZ" -C "$MNT_ROOT"
mkdir -p "$MNT_ROOT/boot"

if [[ ! -e "$MNT_ROOT/sbin/init_single_core" ]]; then
  ln -s /sbin/init "$MNT_ROOT/sbin/init_single_core"
fi

sync

echo ""
echo "=== [4/4] Verification ==="
ls -lh "$MNT_BOOT/boot/"
echo "Verified embedded CMDLINE:"
(strings "$MNT_BOOT/boot/vmlinux.oct2-mp" | grep -m 1 '^CMDLINE:') || true
df -h "$MNT_BOOT" "$MNT_ROOT"

cleanup
trap - EXIT

echo ""
echo "SUCCESS! Safely disconnect $DEV, install it into your Palo Alto PA-200, and power it on."
echo "  - RAM configured   : $RAM_DESC"
echo "  - Serial console   : 9600 8-N-1 (no flow control)"
echo "  - NethSecurity UI  : https://192.168.1.1 (or https://192.168.1.1:9090)"
echo "  - Default login    : root / Nethesis,1234 (connect to MGMT, lan1, lan2, or lan3)"
echo "  - WAN (DHCP)       : lan0 (leftmost data port)"
echo "  - VyOS-like CLI    : vtysh (FRR BGP/OSPF/RIP/BFD) & pa200-cli"
