#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# Build a compact (~13-16 MB) OpenWrt 25.12.5 RAM Installer ELF for the
# Palo Alto Networks PA-200 (TFTP + USB / HTTP installation without opening
# the chassis).
#
# Usage:
#   ./scripts/build_installer_initramfs.sh [--reuse-work] [-j N]

set -euo pipefail

PROJ_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "$PROJ_DIR/build.conf"

PA200_DIR="$PROJ_DIR/pa200"
INST_DIR="$PROJ_DIR/installer"
RELEASE_DIR="$PROJ_DIR/release"
OPENWRT_REPO="https://github.com/openwrt/openwrt.git"

REUSE_WORK=0
JOBS="$(nproc)"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --reuse-work) REUSE_WORK=1 ;;
    -j)           shift; JOBS="${1:-$(nproc)}" ;;
    -j*)          JOBS="${1#-j}" ;;
    -h|--help)
      echo "Usage: $0 [--reuse-work] [-j N]"
      echo "  --reuse-work  Reuse existing ./work/openwrt toolchain & kernel build"
      exit 0
      ;;
    *) echo "ERROR: Unknown option: $1"; exit 1 ;;
  esac
  shift
done

if [[ "$REUSE_WORK" -eq 1 && -d "$PROJ_DIR/work/openwrt/.git" ]]; then
  WORK_OPENWRT="$PROJ_DIR/work/openwrt"
  echo "=== Reusing existing OpenWrt tree & toolchain in $WORK_OPENWRT ==="
else
  WORK_OPENWRT="$PROJ_DIR/work-installer/openwrt"
  mkdir -p "$(dirname "$WORK_OPENWRT")"
  if [[ ! -d "$WORK_OPENWRT/.git" ]]; then
    echo "=== Cloning OpenWrt ($OWRT_VERSION) for RAM Installer ==="
    git clone --depth 1 --branch "$OWRT_VERSION" "$OPENWRT_REPO" "$WORK_OPENWRT"
  fi
  echo "=== Applying PA-200 Linux 6.12 hardware port ==="
  cp -a "$PA200_DIR/files/." "$WORK_OPENWRT/"
  if ! grep -q "paloalto_pa200" "$WORK_OPENWRT/target/linux/octeon/image/Makefile"; then
    (cd "$WORK_OPENWRT" && git apply "$PA200_DIR/paloalto-pa200-openwrt-25.12.patch")
  fi
  echo "=== Updating OpenWrt feeds ==="
  (cd "$WORK_OPENWRT" && ./scripts/feeds update packages && ./scripts/feeds install -a -p packages)
fi

# Back up any existing files/ and .config when reusing main work/openwrt
BACKUP_DIR=""
if [[ "$REUSE_WORK" -eq 1 ]]; then
  BACKUP_DIR="$(mktemp -d /tmp/pa200_inst_bak.XXXXXX)"
  [[ -f "$WORK_OPENWRT/.config" ]] && cp "$WORK_OPENWRT/.config" "$BACKUP_DIR/.config"
  [[ -d "$WORK_OPENWRT/files" ]] && mv "$WORK_OPENWRT/files" "$BACKUP_DIR/files"
  restore_work() {
    rm -rf "$WORK_OPENWRT/files"
    [[ -d "$BACKUP_DIR/files" ]] && mv "$BACKUP_DIR/files" "$WORK_OPENWRT/files"
    [[ -f "$BACKUP_DIR/.config" ]] && mv "$BACKUP_DIR/.config" "$WORK_OPENWRT/.config"
    rm -rf "$BACKUP_DIR"
  }
  trap restore_work EXIT
fi

echo "=== Staging PA-200 RAM Installer overlay ==="
rm -rf "$WORK_OPENWRT/files"
mkdir -p "$WORK_OPENWRT/files"
cp -a "$INST_DIR/files/." "$WORK_OPENWRT/files/"
chmod +x "$WORK_OPENWRT/files/usr/sbin/pa200-install"

# Patch installer cmdline (RAM initramfs does not mount /dev/sda2 as root!)
cp "$INST_DIR/config/installer.conf" "$WORK_OPENWRT/.config"
(cd "$WORK_OPENWRT" && make defconfig)

echo "=== Building compact PA-200 RAM Installer initramfs ELF (jobs=$JOBS) ==="
(cd "$WORK_OPENWRT" && make -j"$JOBS" V=s || make -j1 V=s)

INST_ELF="$(find "$WORK_OPENWRT/bin/targets/octeon/generic" -maxdepth 1 -name '*paloalto_pa200-initramfs-kernel.bin' | head -n 1 || true)"
if [[ -z "$INST_ELF" || ! -f "$INST_ELF" ]]; then
  echo "ERROR: Installer initramfs ELF not produced in $WORK_OPENWRT/bin/targets/octeon/generic"
  exit 1
fi

mkdir -p "$RELEASE_DIR"
PREFIX="nethsecurity-${NETHSECURITY_VERSION}-octeon-generic-paloalto_pa200"
OUT_ELF="$RELEASE_DIR/${PREFIX}-installer-initramfs.elf"
cp "$INST_ELF" "$OUT_ELF"
chmod +x "$OUT_ELF"

# Patch embedded CMDLINE so TFTP boot uses pure initramfs (no root=/dev/sda2 mount) + auto RAM
python3 - "$OUT_ELF" "-console=ttyS0,9600n8 mem=0" <<'PYEOF'
import sys
path, cmdline = sys.argv[1], sys.argv[2].encode("ascii")
marker, slot_size = b"CMDLINE:", 0x400
with open(path, "r+b") as f:
    data = f.read()
    idx = data.find(marker)
    if idx < 0:
        raise SystemExit("ERROR: CMDLINE: marker not found in installer ELF")
    f.seek(idx + len(marker))
    f.write(cmdline + b"\x00" * (slot_size - len(cmdline)))
PYEOF

(cd "$RELEASE_DIR" && sha256sum "${PREFIX}"* > SHA256SUMS)

echo ""
echo "=== PA-200 RAM Installer ready ==="
ls -lh "$OUT_ELF"
file "$OUT_ELF"
(strings "$OUT_ELF" | grep -m1 '^CMDLINE:') || true
