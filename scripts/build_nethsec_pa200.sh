#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# Reproducible native build script for NethSecurity 8.8.1 (OpenWrt 25.12.5)
# ported to Palo Alto Networks PA-200 (Cavium OCTEON II CN6320, MIPS64).
#
# Usage:
#   ./scripts/build_nethsec_pa200.sh                    # Prepare + compile + package (default RAM: auto)
#   ./scripts/build_nethsec_pa200.sh --ram auto|4|8     # Override default embedded kernel mem= parameter
#   ./scripts/build_nethsec_pa200.sh --prepare-only     # Clone, patch, configure & verify .config without compiling
#   ./scripts/build_nethsec_pa200.sh --menuconfig       # Open OpenWrt menuconfig before compiling
#   ./scripts/build_nethsec_pa200.sh --check-deps       # Only verify host dependencies
#   ./scripts/build_nethsec_pa200.sh --package-release  # Collect compiled artifacts into ./release/
#   ./scripts/build_nethsec_pa200.sh --with-installer   # Also build the compact TFTP+USB RAM installer ELF
#   ./scripts/build_nethsec_pa200.sh --verbose          # Compile with V=sc for debugging

set -euo pipefail

PROJ_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "$PROJ_DIR/build.conf"

WORK_DIR="$PROJ_DIR/work"
OPENWRT_DIR="$WORK_DIR/openwrt"
NETHSEC_DIR="$WORK_DIR/nethsecurity"
HOST_TOOLS_DIR="$PROJ_DIR/.host-tools"
PA200_DIR="$PROJ_DIR/pa200"
OVERLAY_DIR="$PROJ_DIR/nethsec-pa200"
RELEASE_DIR="$PROJ_DIR/release"

OPENWRT_REPO="https://github.com/openwrt/openwrt.git"
NETHSEC_REPO="https://github.com/NethServer/nethsecurity.git"
LLVM_BPF_TAR="llvm-bpf-${LLVM_BPF_VERSION}.Linux-x86_64.tar.zst"
LLVM_BPF_URL="https://downloads.openwrt.org/releases/${OWRT_VERSION#v}/targets/octeon/generic/${LLVM_BPF_TAR}"
NODE_TAR="node-v${NODE_HOST_VERSION}-linux-x64.tar.xz"
NODE_URL="https://nodejs.org/dist/v${NODE_HOST_VERSION}/${NODE_TAR}"

RUN_MENUCONFIG=0
ONLY_CHECK_DEPS=0
ONLY_PACKAGE=0
PREPARE_ONLY=0
WITH_INSTALLER=0
VERBOSE=0
RAM_ARG="${PA200_RAM_DEFAULT:-auto}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --menuconfig) RUN_MENUCONFIG=1 ;;
    --check-deps) ONLY_CHECK_DEPS=1 ;;
    --package-release) ONLY_PACKAGE=1 ;;
    --prepare-only) PREPARE_ONLY=1 ;;
    --with-installer) WITH_INSTALLER=1 ;;
    --verbose) VERBOSE=1 ;;
    --ram)
      shift
      RAM_ARG="${1:-}"
      [[ -z "$RAM_ARG" ]] && { echo "ERROR: --ram requires a value."; exit 1; }
      ;;
    --ram=*)
      RAM_ARG="${1#--ram=}"
      ;;
    -h|--help)
      sed -n '2,15p' "$0"
      exit 0
      ;;
    *)
      echo "Unknown option: $1"
      exit 1
      ;;
  esac
  shift
done

check_deps() {
  local missing=()
  for cmd in git make gcc g++ gawk flex bison python3 rsync unzip wget curl file tar xz zstd patch; do
    command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
  done
  if [[ ${#missing[@]} -gt 0 ]]; then
    echo "ERROR: Missing required host commands: ${missing[*]}"
    echo "On Debian/Ubuntu, install build prerequisites with:"
    echo "  sudo apt update && sudo apt install -y build-essential flex bison g++ gawk gettext git libncurses-dev libssl-dev python3-setuptools rsync swig unzip zlib1g-dev file wget curl zstd xz-utils"
    exit 1
  fi
  echo "Host dependencies OK."
}

resolve_ram_param() {
  local raw="${1,,}"
  case "$raw" in
    ""|"auto"|"0")
      RAM_DESC="Auto-detect (mem=0 — uses all RAM reported by U-Boot)"
      MEM_PARAM="mem=0"
      ;;
    "4"|"4g"|"4gb"|"4096"|"4096m")
      RAM_DESC="4 GB (mem=4096M)"
      MEM_PARAM="mem=4096M"
      ;;
    "8"|"8g"|"8gb"|"8192"|"8192m")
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

ensure_host_node() {
  local node_dir="$HOST_TOOLS_DIR/node-v${NODE_HOST_VERSION}-linux-x64"
  if [[ ! -x "$node_dir/bin/node" || ! -x "$node_dir/bin/npm" ]]; then
    echo "=== Downloading prebuilt Node.js v${NODE_HOST_VERSION} (for ns-ui frontend build) ==="
    mkdir -p "$HOST_TOOLS_DIR"
    curl -fL --retry 3 -o "$HOST_TOOLS_DIR/$NODE_TAR" "$NODE_URL"
    tar -xJf "$HOST_TOOLS_DIR/$NODE_TAR" -C "$HOST_TOOLS_DIR"
    rm -f "$HOST_TOOLS_DIR/$NODE_TAR"
  fi
  export PATH="$node_dir/bin:$PATH"
  echo "Host Node.js ready: $(node -v) / npm $(npm -v)"
}

ensure_prebuilt_llvm_bpf() {
  if [[ ! -f "$OPENWRT_DIR/llvm-bpf/.llvm-version" ]]; then
    echo "=== Downloading prebuilt OpenWrt ${OWRT_VERSION} LLVM-BPF ${LLVM_BPF_VERSION} (for Qosify) ==="
    mkdir -p "$HOST_TOOLS_DIR"
    if [[ ! -f "$HOST_TOOLS_DIR/$LLVM_BPF_TAR" ]]; then
      curl -fL --retry 3 -o "$HOST_TOOLS_DIR/$LLVM_BPF_TAR" "$LLVM_BPF_URL"
    fi
    tar --zstd -xf "$HOST_TOOLS_DIR/$LLVM_BPF_TAR" -C "$OPENWRT_DIR"
    rm -f "$HOST_TOOLS_DIR/$LLVM_BPF_TAR"
  fi
  echo "Prebuilt LLVM-BPF ready: $(cat "$OPENWRT_DIR/llvm-bpf/.llvm-version")"
}

patch_nethsec_for_pa200() {
  echo "=== Adapting NethSecurity ${NETHSECURITY_VERSION} packages for PA-200 (MIPS64 / ext4) ==="
  local nspkg="$OPENWRT_DIR/nspackages"

  # 1. Remove x86_64-only prebuilt netifyd override so OpenWrt compiles open-source
  #    netifyd (v4.4.7) natively from feeds/packages/net/netifyd for MIPS64.
  if [[ -d "$nspkg/netifyd" ]]; then
    echo "  - Removing x86_64-only nspackages/netifyd (using source-built OpenWrt netifyd)"
    rm -rf "$nspkg/netifyd"
  fi

  # 2. Allow ns-ui to build with host Node.js in PATH instead of compiling node/host from C++
  if [[ -f "$nspkg/ns-ui/Makefile" ]]; then
    echo "  - Patching ns-ui/Makefile to use prebuilt host Node.js"
    sed -i 's|^PKG_BUILD_DEPENDS:=node/host|# PKG_BUILD_DEPENDS:=node/host (using prebuilt host node)|' \
      "$nspkg/ns-ui/Makefile"
  fi

  # 3. Make ns-plug/files/ns-download octeon-aware (distfeed-setup is already multi-arch in 8.8.1 / apk)
  if [[ -f "$nspkg/ns-plug/files/ns-download" ]]; then
    echo "  - Patching ns-plug/files/ns-download for octeon PA-200 sysupgrade naming"
    sed -i 's|img_name="nethsecurity-$version-$ARCH-generic-squashfs-combined-efi.img.gz"|if [ "$OPENWRT_BOARD" = "octeon/generic" ]; then img_name="nethsecurity-$version-octeon-generic-paloalto_pa200-ext4-sysupgrade.tar.gz"; else img_name="nethsecurity-$version-$ARCH-generic-squashfs-combined-efi.img.gz"; fi|' \
      "$nspkg/ns-plug/files/ns-download"
  fi

  # 4. Make ns-storage scripts work on full writable ext4 rootfs (when /rom is absent)
  for s in ns-storage-has-free-space ns-storage-setup-partition remove-storage; do
    local sf="$nspkg/ns-storage/files/$s"
    if [[ -f "$sf" ]]; then
      echo "  - Patching ns-storage/files/$s for ext4 rootfs compatibility"
      sed -i 's|part=$(lsblk -ln \| grep "/rom" \| uniq \| awk '\''{print $1}'\'')|part=$(lsblk -ln \| awk '\''$NF=="/rom" \|\| $NF=="/" {print $1; exit}'\'')|g' "$sf"
      sed -i 's|rom_part=$(lsblk -ln \| grep "/rom" \| uniq \| awk '\''{print $1}'\'')|rom_part=$(lsblk -ln \| awk '\''$NF=="/rom" \|\| $NF=="/" {print $1; exit}'\'')|g' "$sf"
    fi
  done

  # 5. Make ns-dpi/files/70dpi resilient when /rom is absent (ext4)
  if [[ -f "$nspkg/ns-dpi/files/70dpi" ]]; then
    sed -i 's|rm -f /etc/netifyd/{netify-categories.json,netify-apps.conf}|[ -d /rom/etc/netifyd ] \&\& rm -f /etc/netifyd/{netify-categories.json,netify-apps.conf}|' \
      "$nspkg/ns-dpi/files/70dpi"
  fi

  # 6. Build VictoriaMetrics & VictoriaLogs with CGO_ENABLED=0 on MIPS64 so they use
  #    pure-Go klauspost/compress/zstd instead of valyala/gozstd (which lacks libzstd_linux_mips64.a)
  for vm_pkg in victoria-metrics victoria-logs; do
    if [[ -f "$nspkg/$vm_pkg/Makefile" ]]; then
      echo "  - Patching $vm_pkg/Makefile for pure-Go zstd on MIPS64 (CGO_ENABLED=0)"
      sed -i '/^GO_PKG_LDFLAGS:=/,/-static/d' "$nspkg/$vm_pkg/Makefile"
      sed -i '/^include \$(TOPDIR)\/feeds\/packages\/lang\/golang\/golang-package\.mk/a GO_PKG_BUILD_VARS += CGO_ENABLED=0\nGO_PKG_DEFAULT_LDFLAGS:=' \
        "$nspkg/$vm_pkg/Makefile"
    fi
  done

  # 7. Make ns-api/files/ns.netifyd compatible with open-source Netifyd v4.4.7
  #    (UUID in /etc/netify.d/agent.uuid, enable_sink option & --enable-sink/--disable-sink)
  if [[ -f "$nspkg/ns-api/files/ns.netifyd" ]]; then
    echo "  - Patching ns-api/files/ns.netifyd for open-source Netifyd v4/v5 compatibility"
    cat <<'EOF' > "$nspkg/ns-api/files/ns.netifyd"
#!/usr/bin/python3
# Copyright (C) 2024 Nethesis S.r.l. — Adapted for PA-200 open-source Netifyd v4/v5
# SPDX-License-Identifier: GPL-2.0-only

import os
import sys
import json
import subprocess
import configparser
from nethsec import utils

UUID_PATHS = ("/etc/netifyd/agent.uuid", "/etc/netify.d/agent.uuid")

def find_uuid_path():
    for p in UUID_PATHS:
        if os.path.exists(p):
            return p
    return None

def status():
    uuid_path = find_uuid_path()
    if not uuid_path:
        try:
            subprocess.run(["/usr/sbin/netifyd", "-p"], check=True, capture_output=True)
        except Exception:
            return utils.generic_error("failed_to_generate_uuid")
        uuid_path = find_uuid_path()

    if not uuid_path:
        return utils.generic_error("failed_to_read_uuid")

    try:
        with open(uuid_path, "r") as f:
            uuid = f.read().strip()
    except Exception:
        return utils.generic_error("failed_to_read_uuid")

    config = configparser.ConfigParser(strict=False)
    config.read("/etc/netifyd.conf")
    if not config.has_section("netifyd"):
        return utils.generic_error("failed_to_read_netifyd_conf")

    if config.has_option("netifyd", "auto_informatics"):
        enable_sink = config.get("netifyd", "auto_informatics").strip().lower()
    elif config.has_option("netifyd", "enable_sink"):
        enable_sink = config.get("netifyd", "enable_sink").strip().lower()
    else:
        enable_sink = "no"

    return {"enabled": enable_sink == "yes", "uuid": uuid}

def _run_toggle(flags, err_key):
    for flag in flags:
        res = subprocess.run(["/usr/sbin/netifyd", flag], capture_output=True)
        if res.returncode == 0:
            return {"result": "success"}
    return utils.generic_error(err_key)

def enable():
    return _run_toggle(["--enable-informatics", "--enable-sink"], "failed_to_enable_sink")

def disable():
    return _run_toggle(["--disable-informatics", "--disable-sink"], "failed_to_disable_sink")

cmd = sys.argv[1]
if cmd == "list":
    print(json.dumps({"enable": {}, "disable": {}, "status": {}}))
else:
    action = sys.argv[2]
    if action == "enable":
        ret = enable()
    elif action == "status":
        ret = status()
    elif action == "disable":
        ret = disable()
    else:
        ret = utils.generic_error("unknown_action")
    print(json.dumps(ret))
EOF
    chmod 755 "$nspkg/ns-api/files/ns.netifyd"
  fi
}

generate_config() {
  echo "=== Generating NethSecurity ${NETHSECURITY_VERSION} + PA-200 .config ==="
  rm -f "$OPENWRT_DIR/.config"

  # Exclude x86-specific, container-specific, ImageBuilder, or overridden NethSecurity config fragments
  local skip_list=" image_builder.conf network_cards.conf vmware.conf qemu.conf images.conf build_logs.conf download_cache.conf ccache.conf qosify.conf snort3.conf netifyd.conf "
  for file in "$NETHSEC_DIR"/config/*.conf; do
    [[ -f "$file" ]] || continue
    local bn
    bn="$(basename "$file")"
    if [[ "$skip_list" == *" $bn "* ]]; then
      echo "  - Skipping x86/container fragment: $bn (handled by PA-200 overrides)"
      continue
    fi
    cat "$file" >> "$OPENWRT_DIR/.config"
    printf '\n' >> "$OPENWRT_DIR/.config"
  done

  # NethSecurity branding & version metadata
  cat <<EOF >> "$OPENWRT_DIR/.config"
CONFIG_VERSION_BUG_URL="https://github.com/ph7ti/port_nethsecurity_to_pa200/issues"
CONFIG_VERSION_DIST="NethSecurity"
CONFIG_VERSION_HOME_URL="https://github.com/ph7ti/port_nethsecurity_to_pa200"
CONFIG_VERSION_MANUFACTURER="Nethesis / PA-200 Community Port"
CONFIG_VERSION_MANUFACTURER_URL="https://www.nethesis.it"
CONFIG_VERSION_NUMBER="${NETHSECURITY_VERSION}-pa200"
CONFIG_VERSION_CODE="${OWRT_VERSION}"
CONFIG_VERSION_PRODUCT="NethSecurity"
CONFIG_VERSION_REPO="https://updates.nethsecurity.nethserver.org/${REPO_CHANNEL}/${NETHSECURITY_VERSION}"
CONFIG_VERSION_SUPPORT_URL="https://community.nethserver.org"
EOF

  # PA-200 target, MIPS64 compatibility overrides, and VyOS-like/hardware extras
  cat "$OVERLAY_DIR/config/pa200.target.conf" >> "$OPENWRT_DIR/.config"
  printf '\n' >> "$OPENWRT_DIR/.config"
  cat "$OVERLAY_DIR/config/pa200-overrides.conf" >> "$OPENWRT_DIR/.config"
  printf '\n' >> "$OPENWRT_DIR/.config"
  cat "$OVERLAY_DIR/config/pa200-extras.conf" >> "$OPENWRT_DIR/.config"
  printf '\n' >> "$OPENWRT_DIR/.config"

  # Re-enforce critical overrides at the bottom so they win over any earlier fragment
  cat <<'EOF' >> "$OPENWRT_DIR/.config"
# Final PA-200 enforcement
CONFIG_TARGET_octeon=y
CONFIG_TARGET_octeon_generic=y
CONFIG_TARGET_octeon_generic_DEVICE_paloalto_pa200=y
# CONFIG_TARGET_ROOTFS_SQUASHFS is not set
CONFIG_TARGET_ROOTFS_EXT4FS=y
CONFIG_TARGET_ROOTFS_TARGZ=y
# CONFIG_TARGET_ROOTFS_INITRAMFS is not set
# CONFIG_PACKAGE_vectorscan is not set
# CONFIG_PACKAGE_ns-monitoring is not set
# CONFIG_IB is not set
# CONFIG_IB_STANDALONE is not set
# CONFIG_BPF_TOOLCHAIN_BUILD_LLVM is not set
CONFIG_DEVEL=y
CONFIG_BPF_TOOLCHAIN_PREBUILT=y
CONFIG_USE_LLVM_PREBUILT=y
CONFIG_AUTOREMOVE=y
# CONFIG_CCACHE is not set
# CONFIG_BUILD_LOG is not set
CONFIG_BUILD_LOG_DIR=""
CONFIG_DOWNLOAD_FOLDER=""
EOF

  (cd "$OPENWRT_DIR" && make defconfig)

  echo "=== Verifying key symbols in resolved .config ==="
  (cd "$OPENWRT_DIR" && grep -E '^(CONFIG_TARGET_octeon_generic_DEVICE_paloalto_pa200|CONFIG_TARGET_ROOTFS_(EXT4FS|TARGZ|INITRAMFS|SQUASHFS)|CONFIG_PACKAGE_(ns-ui|ns-api|ns-api-server|ns-monitoring|telegraf|victoria-metrics|snort3|vectorscan|qosify|netifyd|frr|frr-bgpd|frr-ospfd|kmod-wireguard|kmod-iwlwifi)|CONFIG_USE_LLVM_PREBUILT|CONFIG_BPF_TOOLCHAIN_PREBUILT|CONFIG_AUTOREMOVE|CONFIG_IB)=' .config | sort)
}

package_release() {
  local bin_dir="$OPENWRT_DIR/bin/targets/octeon/generic"
  local sysupgrade rootfs initramfs manifest
  sysupgrade="$(find "$bin_dir" -maxdepth 1 -name '*paloalto_pa200-ext4-sysupgrade.tar.gz' | head -n 1 || true)"
  rootfs="$(find "$bin_dir" -maxdepth 1 -name '*paloalto_pa200-rootfs.tar.gz' | head -n 1 || true)"
  initramfs="$(find "$bin_dir" -maxdepth 1 -name '*paloalto_pa200-initramfs-kernel.bin' | head -n 1 || true)"
  manifest="$(find "$bin_dir" -maxdepth 1 -name '*paloalto_pa200.manifest' | head -n 1 || true)"

  if [[ -z "$sysupgrade" || -z "$rootfs" ]]; then
    echo "ERROR: Compiled NethSecurity PA-200 artifacts not found in $bin_dir. Run the build first."
    exit 1
  fi

  echo "=== Verifying archive integrity before packaging ==="
  gzip -t "$rootfs"
  gzip -t "$sysupgrade"

  mkdir -p "$RELEASE_DIR"
  rm -f "$RELEASE_DIR"/nethsecurity-*-paloalto_pa200* "$RELEASE_DIR/SHA256SUMS"

  local prefix="nethsecurity-${NETHSECURITY_VERSION}-octeon-generic-paloalto_pa200"
  local tmp_extract
  tmp_extract="$(mktemp -d /tmp/pa200_ns_rel.XXXXXX)"
  trap 'rm -rf "$tmp_extract"' RETURN

  # Extract only the ~13 MB kernel ELF (avoids unpacking the full 512 MB ext4 root image into /tmp)
  tar -xzf "$sysupgrade" -C "$tmp_extract" --wildcards 'sysupgrade-*/kernel'
  cp "$tmp_extract"/sysupgrade-*/kernel "$RELEASE_DIR/${prefix}-vmlinux.elf"
  chmod +x "$RELEASE_DIR/${prefix}-vmlinux.elf"
  cp "$rootfs" "$RELEASE_DIR/${prefix}-rootfs.tar.gz"
  cp "$sysupgrade" "$RELEASE_DIR/${prefix}-ext4-sysupgrade.tar.gz"
  [[ -n "$initramfs" && -f "$initramfs" ]] && cp "$initramfs" "$RELEASE_DIR/${prefix}-initramfs-kernel.bin"
  [[ -n "$manifest" && -f "$manifest" ]] && cp "$manifest" "$RELEASE_DIR/${prefix}.manifest"

  (cd "$RELEASE_DIR" && sha256sum "${prefix}"* > SHA256SUMS)

  echo ""
  echo "=== Release artifacts ready in $RELEASE_DIR ==="
  ls -lh "$RELEASE_DIR"
  echo ""
  cat "$RELEASE_DIR/SHA256SUMS"
}

if [[ "$ONLY_CHECK_DEPS" -eq 1 ]]; then
  check_deps
  exit 0
fi

if [[ "$ONLY_PACKAGE" -eq 1 ]]; then
  package_release
  exit 0
fi

check_deps
resolve_ram_param "$RAM_ARG"
echo "Selected PA-200 kernel RAM setting: $RAM_DESC"

mkdir -p "$WORK_DIR"
ensure_host_node

if [[ ! -d "$OPENWRT_DIR/.git" ]]; then
  echo "=== [1/7] Cloning OpenWrt ($OWRT_VERSION) ==="
  git clone --depth 1 --branch "$OWRT_VERSION" "$OPENWRT_REPO" "$OPENWRT_DIR"
else
  echo "=== [1/7] Existing OpenWrt checkout detected in $OPENWRT_DIR ==="
fi

if [[ ! -d "$NETHSEC_DIR/.git" ]]; then
  echo "=== [2/7] Cloning NethSecurity ($NETHSECURITY_VERSION) ==="
  git clone --depth 1 --branch "$NETHSECURITY_VERSION" "$NETHSEC_REPO" "$NETHSEC_DIR"
else
  echo "=== [2/7] Existing NethSecurity checkout detected in $NETHSEC_DIR ==="
fi

ensure_prebuilt_llvm_bpf

echo "=== [3/7] Applying Palo Alto PA-200 hardware support (DTS, Linux 6.12 SMP/Fan/LEDs) ==="
cp -a "$PA200_DIR/files/." "$OPENWRT_DIR/"
if [[ ! -f "$OPENWRT_DIR/.pa200_patch_applied" ]]; then
  if (cd "$OPENWRT_DIR" && git apply --check "$PA200_DIR/paloalto-pa200-openwrt-25.12.patch" 2>/dev/null); then
    (cd "$OPENWRT_DIR" && git apply "$PA200_DIR/paloalto-pa200-openwrt-25.12.patch")
    echo "PA-200 25.12 patch applied cleanly."
  else
    echo "Applying PA-200 25.12 patch with fuzz tolerance..."
    (cd "$OPENWRT_DIR" && patch -p1 -N --forward -F 3 < "$PA200_DIR/paloalto-pa200-openwrt-25.12.patch")
  fi
  touch "$OPENWRT_DIR/.pa200_patch_applied"
else
  echo "PA-200 patch already applied — skipping."
fi

# Set default kernel RAM parameter in PA200_CMDLINE
sed -i -E "s|^PA200_CMDLINE:=.*|PA200_CMDLINE:=-console=ttyS0,9600n8 root=/dev/sda2 rootfstype=ext4,ext3,ext2 rootwait ${MEM_PARAM}|" \
  "$OPENWRT_DIR/target/linux/octeon/image/Makefile"

echo "=== [4/7] Updating OpenWrt feeds & applying NethSecurity patches ==="
(
  cd "$OPENWRT_DIR"
  sed -i '/routing/d; /video/d' feeds.conf.default
  if ! grep -q '^src-link nethsecurity ' feeds.conf.default; then
    ./scripts/feeds update -a
  fi
)

if [[ ! -f "$OPENWRT_DIR/.nethsec_patches_applied" ]]; then
  echo "  - Applying NethSecurity upstream patches..."
  rm -rf "$OPENWRT_DIR/patches"
  cp -a "$NETHSEC_DIR/patches" "$OPENWRT_DIR/patches"
  (cd "$OPENWRT_DIR" && sh "$NETHSEC_DIR/builder/apply-patches.sh")
  touch "$OPENWRT_DIR/.nethsec_patches_applied"
else
  echo "  - NethSecurity upstream patches already applied — skipping."
fi

echo "=== [5/7] Installing NethSecurity feed & PA-200 overlay files ==="
rm -rf "$OPENWRT_DIR/nspackages"
cp -a "$NETHSEC_DIR/packages" "$OPENWRT_DIR/nspackages"
patch_nethsec_for_pa200

(
  cd "$OPENWRT_DIR"
  if ! grep -q '^src-link nethsecurity ' feeds.conf.default; then
    sed -i "1isrc-link nethsecurity $OPENWRT_DIR/nspackages" feeds.conf.default
  fi
  ./scripts/feeds update nethsecurity
  ./scripts/feeds install -a
)

# Copy NethSecurity base overlay files, then layer PA-200 NethSecurity customizations on top
rm -rf "$OPENWRT_DIR/files"
cp -a "$NETHSEC_DIR/files" "$OPENWRT_DIR/files"
echo "${REPO_CHANNEL}" > "$OPENWRT_DIR/files/etc/repo-channel"
cp -a "$OVERLAY_DIR/files/." "$OPENWRT_DIR/files/"
chmod 755 "$OPENWRT_DIR/files/etc/uci-defaults/99-pa200-nethsec-init" \
          "$OPENWRT_DIR/files/usr/bin/pa200-cli" \
          "$OPENWRT_DIR/files/usr/libexec/telegraf-pa200-hwmon" \
          "$OPENWRT_DIR/files/usr/sbin/pa200-usb-provision" \
          "$OPENWRT_DIR/files/etc/hotplug.d/block/95-pa200-usb-provision"

echo "=== [6/7] Configuring OpenWrt + NethSecurity for PA-200 ==="
generate_config

if [[ "$RUN_MENUCONFIG" -eq 1 ]]; then
  (cd "$OPENWRT_DIR" && make menuconfig)
fi

if [[ "$PREPARE_ONLY" -eq 1 ]]; then
  echo ""
  echo "=== Preparation complete (--prepare-only). Ready to compile! ==="
  exit 0
fi

echo "=== [7/7] Downloading sources & compiling ($(nproc) parallel jobs) ==="
MAKE_FLAGS=(-j"$(nproc)")
if [[ "$VERBOSE" -eq 1 ]]; then
  MAKE_FLAGS+=(V=sc)
fi
(
  cd "$OPENWRT_DIR"
  make -j"$(nproc)" download
  make "${MAKE_FLAGS[@]}" tools/install toolchain/install target/linux/compile package/compile
  # Reclaim Go module/build caches (~5-6 GB) before final rootfs/image assembly
  rm -rf dl/go-mod-cache tmp/go-build
  make "${MAKE_FLAGS[@]}" package/install target/linux/install package/index
)

package_release

if [[ "$WITH_INSTALLER" -eq 1 ]]; then
  echo ""
  echo "=== Building companion TFTP+USB RAM Installer ELF (reusing work/openwrt toolchain) ==="
  "$PROJ_DIR/scripts/build_installer_initramfs.sh" --reuse-work
fi
