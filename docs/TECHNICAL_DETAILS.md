# Technical Details: Porting OpenWrt 25.12.5 & NethSecurity 8.8.1 to the Palo Alto PA-200

> [Back to README](../README.md) | [Hardware Findings](HARDWARE_FINDINGS.md) | [Notes for Other Ports](NOTES_FOR_OTHER_PORTS.md)

This document explains every engineering decision, kernel patch, Device Tree node, bootloader mechanism, and NethSecurity build adaptation required to run **NethSecurity 8.8.1 (OpenWrt `v25.12.5` / Linux `6.12.94` / `apk`)** on the **Palo Alto Networks PA-200** (`MERLIN` rev `1.0`, Cavium OCTEON II `CN6320-AAP` pass 2.2, MIPS64 Big-Endian).

---

## 1. Stock U-Boot Boot Chain (Zero-Brick Autoboot Strategy)

Inspecting `/boot/u-boot-merlin_mp.bin` and running `printenv` on `U-Boot 4.1.6.0-7` (Apr 2012) revealed the default environment:

```text
bootcmd=$(kld); $(boot)
kernel=vmlinux.oct2-mp
extra=quiet
mem=2560
console=console=ttyS0,9600n8
rootfs=root=/dev/sda$(partition)
kld=ext2load ide 2:$(kernel_partition) $(loadaddr) /boot/$(kernel)
boot=bootoctlinux $(loadaddr) $(console) $(rw) mem=$(mem) $(rootfs) numcores=$(numcores) $(extra) mtdparts=$(mtdparts) init=/sbin/init_single_core
loadaddr=0x20000000
numcores=2
partition=1
kernel_partition=1
```

Key design takeaways:
1. **No cryptographic signature verification:** `verify not supported` — U-Boot loads any valid 64-bit big-endian MIPS64 ELF image (`vmlinux.elf`, single `LOAD` segment at `0xffffffff81100000`).
2. **Automatic fallback to partition 1 (`ide 2:1`):** At startup, U-Boot probes partition 6 (`ide 2:6`, stock `panrepo`). When partition 6 does not exist on our 2-partition SSD, U-Boot prints `** Bad partition - ide 2:6 **` and cleanly falls back to `kernel_partition=1`, loading `/boot/vmlinux.oct2-mp` automatically after 5 seconds.
3. **Classic `ext3` requirement for `/boot`:** U-Boot 2012's `ext2fs.c` does **not** support `ext4` extents, 64-bit metadata, or `metadata_csum` (and expects 128-byte inodes). Therefore, **`/dev/sda1`** is formatted as **128 MiB classic `ext3`** (`mkfs.ext3 -b 4096 -I 128 -O ^extent,^64bit,^metadata_csum`) holding `/boot/vmlinux.oct2-mp`, while **`/dev/sda2`** uses full modern **`ext4`** for NethSecurity's writable root filesystem (`/`).
4. **Zero NOR flash modification:** No `setenv`/`saveenv` or U-Boot flashing is ever performed. Swapping back the original SSD restores stock PAN-OS immediately.

---

## 2. Kernel Command Line Override & The Critical `mem=2560` Bug Fix

Stock U-Boot passes four parameters that break mainline Linux 6.x:
* `root=/dev/sda1` (our rootfs is on `/dev/sda2`)
* `init=/sbin/init_single_core` (absent in OpenWrt)
* `quiet` (suppresses serial console output)
* **`mem=2560` (unitless!)** — Cavium's 2.6.32 SDK treated unitless `mem=2560` as **2560 MiB**; mainline Linux 6.x (`memparse()`) interprets it as **2560 bytes**, causing an immediate early `Kernel panic: early_init_dt_alloc_memory_arch`.

### The Fix (`pa200/paloalto-pa200-openwrt-25.12.patch` → `120-cmdline-hack.patch`)
Leaving `mem=4096M` or `mem=8192M` in `arcs_cmdline` also triggers generic MIPS `early_parse_mem()`, which clobbers Octeon's `cvmx_bootmem` map (`Incompatible bootmem descriptor version: 0.0`). Therefore `octeon_use_image_cmdline()` was extended (using `strscpy` for Linux 6.12) to:
1. Reset `max_memory = ULLONG_MAX; reserve_low_mem = 0;` when replacing U-Boot's command line (`-` prefix via `CONFIG_IMAGE_CMDLINE_HACK=y`).
2. Parse any explicit `mem=...` token into `max_memory` (`mem=0` → `ULLONG_MAX`, unlocking all RAM detected by U-Boot).
3. **Strip `mem=...` from `arcs_cmdline` via `memmove()`** before generic MIPS early param parsing runs.

Our default kernel command line for NethSecurity PA-200 is:
```text
PA200_CMDLINE:=-console=ttyS0,9600n8 root=/dev/sda2 rootfstype=ext4,ext3,ext2 rootwait mem=0
```
Verified live on an upgraded 8 GB PA-200 ([logs/bootlog.txt](../logs/bootlog.txt)):
```text
Memory: 8137748K/8361720K available (9076K kernel code, 970K rwdata, 2392K rodata, 1308K init, 323K bss, 223972K reserved, 0K cma-reserved)
```
Additionally, `scripts/flash_pa200_ssd.sh` can patch the 1024-byte `CMDLINE:` slot inside `/boot/vmlinux.oct2-mp` at flash time (`--ram auto|4|8|<MB>`), so a single release ELF supports any RAM size without recompiling.

---

## 3. Custom Device Tree (`cn6320_paloalto_pa200.dts`)

File: [cn6320_paloalto_pa200.dts](../pa200/files/target/linux/octeon/files/arch/mips/boot/dts/cavium-octeon/cn6320_paloalto_pa200.dts)

Built on Linux 6.12's `/include/ "octeon_3xxx.dtsi"` and embedded into the kernel ELF `.appended_dtb` section (`CONFIG_MIPS_ELF_APPENDED_DTB=y` + `append-dtb-elf`):

| Subsystem | DTS Configuration | Purpose |
| :--- | :--- | :--- |
| **UART0 / UART1** | `clock-frequency = <800000000>`, `current-speed = <9600>` | Matches CN6320's 800 MHz IO clock and stock U-Boot console baud rate. |
| **Bootbus / NOR Flash** | `/delete-node/ bootbus@1180000000000;` | Keeps U-Boot CS timings intact and prevents Linux from exposing the 8 MiB U-Boot NOR flash as writable. |
| **USB 2.0 (CN6320)** | `/delete-node/ usbn@1180068000000;` + `uctl@118006f000000` (`ehci` + `ohci`, IRQ `<0 56>`) | CN6320 uses `uctl` rather than CN5xxx `usbn`. |
| **Data Ethernet PHYs** | `smi0` (`0x1180000001800`): `phy0`–`phy3` @ `0..3` → `pip/interface@0/ethernet@0..3` (`lan0`–`lan3`) | Binds the 4 SGMII ports to the **Marvell 88E1240** Quad Gigabit PHY (`0x01410e31`). |
| **Mgmt Ethernet PHY** | `smi1` (`0x1180000001900`): `mgmtphy` @ `0` → `mix0` (`mgmt0`) | Binds `octeon_mgmt` to the **Broadcom BCM5241** 10/100 MII PHY (`0x0143bc31`). |
| **Factory MACs** | `local-mac-address = [ 00 00 00 00 00 00 ];` + `/aliases` (`mix0`, `pip`) | Populates the real factory MAC addresses from `octeon_bootinfo->mac_addr_base`. |
| **I2C, RTC & Hwmon** | `twsi0`: `jc42@18`, `jc42@19`, `hwmon@2c` (`winbond,w83792d`), `rtc@6f` (`xicor,x1205`) + `twsi1` | Auto-probes both DDR3 thermal sensors, Winbond W83792G monitor/fan controller, and X1226 RTC. |

---

## 4. Kernel Patches & Drivers (`target/linux/octeon`)

* **Built-in (`=y`) hardware drivers (`config-6.12`):** `CONFIG_SATA_SIL24=y` (PCIe Silicon Image SiI3132 SATA II — **not AHCI**), `CONFIG_MARVELL_PHY=y`, `CONFIG_BROADCOM_PHY=y`, `CONFIG_BCM_NET_PHYLIB=y`, `CONFIG_RTC_DRV_X1205=y`, `CONFIG_SENSORS_W83792D=y`, `CONFIG_SENSORS_JC42=y`, `CONFIG_SENSORS_LM75=y`, `CONFIG_I2C_CHARDEV=y`.
* **Power & Idle Tuning (`config-6.12`):** `# CONFIG_OCTEON_ILM is not set` (eliminates 1,000 IRQ/s idle wakeups), `CONFIG_NO_HZ_IDLE=y` (tickless idle), `CONFIG_PCIEASPM_POWERSAVE=y`.
* **Dual-Core SMP & CPLD 11-LED Driver ([410-pa200-smp-and-bootbus.patch](../pa200/files/target/linux/octeon/patches-6.12/410-pa200-smp-and-bootbus.patch)):**
  * Merges `octeon_boot_desc_ptr->core_mask` into `sysinfo->core_mask.coremask_bitmap[0]` so both CN6320 cores (`0-1`) come online (`smp: Brought up 1 node, 2 CPUs`).
  * Maps the Lattice `LCMXO640C` CPLD on Bootbus CS2 (`0x1b040000`, 8-bit) and exposes all 11 front-panel LEDs as `/sys/class/leds/pa200:*` while protecting `RESET_CTRL` (offset 2) and `PW_SHUTDOWN` (offset 6).
* **Variable Fan PWM Pre-Scale ([411-pa200-w83792d-pwm-prescale.patch](../pa200/files/target/linux/octeon/patches-6.12/411-pa200-w83792d-pwm-prescale.patch)):**
  * Writes `0x82 = 0xff` (~23 Hz low-frequency PWM) on `paloalto,pa-200`, unlocking quiet variable speed (~2,678–4,115 RPM) on `FAN2` instead of the stock U-Boot ~1.5 kHz full-speed lock; paired with `pa200-fancontrol` (which defaults to `fan1_mode='always'` so an auxiliary `FAN1` near the DDR3 DIMMs runs in DC mode `pwm1_mode = 0` out of the box).
* **ECC DDR3 EDAC Fix ([412-pa200-edac-lmc-grain.patch](../pa200/files/target/linux/octeon/patches-6.12/412-pa200-edac-lmc-grain.patch)):**
  * Initializes `mci->dimms[0]->grain = 8` (64-bit ECC bus width) to prevent Linux 6.x `WARN_ON_ONCE(!e->grain)` stack traces on corrected ECC events.
* **OpenWrt Board Support:**
  * `01_sysinfo`: avoids `CVMX_BOARD_TYPE_MERLIN` / `UBNT_E200` enum collision via Device Tree compatible string (`paloalto,pa-200`).
  * `01_network`: assigns `mgmt0 lan1 lan2 lan3` to `lan` (`br-lan`, `192.168.1.1`) and `lan0` to `wan` (DHCP).
  * `01_leds` + `99-pa200-init`: switches `STATUS` LED to solid green after boot and enables `pa200-fancontrol` (guarded for `apk` vs legacy `opkg`).
  * `lib/upgrade/platform.sh` + `lib/preinit/79_move_config` (`v0.3.1` hardened `sysupgrade`):
    * **Fast single-pass header-only `platform_check_image()` (~2s vs ~55s):** Reads only the first 16 MiB compressed / 20 MiB uncompressed (`dd | gzip -dc | head -c 20971520 | tar -tvf -`) so `procd` (PID 1) never starves the 5-second `octeon_wdt` hardware watchdog or triggers Web UI XHR timeouts.
    * **Auto-expand `/dev/sda2` & preserve 8 GB RAM / custom `root=`:** Bundles `e2fsck`, `resize2fs`, and `pa200-patch-cmdline` in `RAMFS_COPY_BIN` (with `resize2fs` installed by default) to expand `/dev/sda2` back to full SSD capacity immediately after flashing and preserve `mem=0` / hybrid USB `root=` settings.
    * **Automatic config restore:** `79_move_config` moves `/mnt/sysupgrade.tgz` from `/dev/sda1` (`ext3`) back to `/` on first boot after `sysupgrade`.

---

## 5. Porting NethSecurity 8.8.1 from `x86_64` to PA-200 (`mips64_octeonplus`)

Upstream **NethSecurity 8.8.1** targets OpenWrt **`v25.12.5`** (Linux `6.12.94` / `apk`) on **`x86_64`** inside a Podman container. To run natively and cleanly on the PA-200 (MIPS64 Big-Endian), [scripts/build_nethsec_pa200.sh](../scripts/build_nethsec_pa200.sh) and [nethsec-pa200/](../nethsec-pa200/) perform the following adaptations:

| Component | Upstream NethSecurity 8.8.1 (`x86_64`) | PA-200 Port Adaptation (`mips64_octeonplus`) |
| :--- | :--- | :--- |
| **Target & Image Format** | `x86/64`, SquashFS + GRUB EFI (`images.conf`) + `image_builder.conf` | `octeon/generic/paloalto_pa200`, `EXT4FS=y`, `TARGZ=y`, `PARTSIZE=512`, `SQUASHFS=n`, `INITRAMFS=n`, `IB=n`, `GRUB_IMAGES=n` (`pa200.target.conf`). |
| **Netifyd (DPI) & `ns.netifyd`** | `nspackages/netifyd` downloads closed-source prebuilt v5.x binaries + plugins from `updates.nethsecurity.nethserver.org` (**HTTP 404 on MIPS64/ARM**) | Removes `nspackages/netifyd` override so OpenWrt compiles open-source **`netifyd 4.4.7`** natively for MIPS64; patches `ns-api/files/ns.netifyd` to support both `/etc/netifyd/agent.uuid` and `/etc/netify.d/agent.uuid` plus `enable_sink` / `--enable-sink`, eliminating `Ubus request failed (ns.netifyd status)`. |
| **Snort 3.10 (IDS/IPS)** | Enables `CONFIG_PACKAGE_vectorscan=y` (SIMD-only for x86/ARM/PPC) | Disables `vectorscan` (`pa200-overrides.conf`); Snort 3.10 compiles natively for MIPS64 with **LuaJIT** + **gperftools** + **libunwind** + **libdaq3** + **nft-queue**. |
| **Qosify (eBPF + CAKE)** | Sets `CONFIG_BPF_TOOLCHAIN_BUILD_LLVM=y` (builds full LLVM from source: ~15 GB disk + ~45 min) | Downloads official OpenWrt `v25.12.5` prebuilt **`llvm-bpf-21.1.6.Linux-x86_64.tar.zst`** into `llvm-bpf/` and sets `CONFIG_BPF_TOOLCHAIN_PREBUILT=y` + `CONFIG_USE_LLVM_PREBUILT=y`. |
| **NethSecurity Web UI (`ns-ui 2.29.1`)** | Depends on OpenWrt `node/host` (compiles Node.js 22 C++/V8 from source: ~4.5 GB + ~35 min) | Downloads official prebuilt **Node.js v22.23.5 Linux x64** binary into `.host-tools/` and builds the identical `PKGARCH:=all` Vue bundle (`/www-ns`) in seconds. |
| **VictoriaMetrics & VictoriaLogs (`zstd`)** | Builds with CGO linking `valyala/gozstd` (`libzstd_linux_*.a`, absent for `mips64`) | Patches `victoria-metrics` (`1.146.0`) and `victoria-logs` (`1.51.0`) Makefiles with `GO_PKG_BUILD_VARS += CGO_ENABLED=0` and `GO_PKG_DEFAULT_LDFLAGS:=`, switching `lib/encoding/zstd` cleanly to pure-Go `klauspost/compress/zstd` (static MIPS64 Big-Endian binary). |
| **Go Services (`ns-api-server`, `telegraf`, `ns-monitoring`)** | All enabled on `x86_64` | **`ns-api-server 1.6.0`** and **`telegraf 1.39.1`** cross-compile natively for `mips64`. **`ns-monitoring 1.2.1`** (`ns-flows`) is disabled because `modernc.org/libc@v1.73.0` does not yet support `linux_mips64`. |
| **`ns-plug` (`distfeed-setup`, `ns-download`)** | 8.8.1 `distfeed-setup` is already multi-arch (`apk` with `$DISTRIB_TARGET`/`$DISTRIB_ARCH`); `ns-download` hardcodes x86 EFI image filename | Keeps upstream multi-arch `apk` `distfeed-setup`; patches `ns-download` for PA-200 `ext4-sysupgrade.tar.gz` naming. |
| **`ns-storage` & `ns-dpi/70dpi`** | Assumes SquashFS `/rom` mount | Patched to fall back to root mount `/` (`findmnt`/`lsblk`) on writable `ext4` rootfs. |
| **x86 PCIe NICs & VM Tools** | `network_cards.conf` (`bnx2x`, `i40e`, `vmxnet3`, `e100`, `8139`), `vmware.conf`, `qemu.conf` | Excluded via `build_nethsec_pa200.sh` and `pa200-overrides.conf`. |
| **Build Host Footprint** | Container paths `/home/buildbot/openwrt/*` + `ccache` | Native host build with `CONFIG_DEVEL=y` + `CONFIG_AUTOREMOVE=y`, no `ccache`, clean relative paths (~10–14 GB peak disk including Go module cache). |
| **"VyOS-like" Routing & CLI** | Not included by default | Adds **FRRouting 10.4.1** (`zebra`, `staticd`, `bgpd`, `ospfd`, `ospf6d`, `ripd`, `bfdd`, `watchfrr`, `vtysh`) + **`pa200-cli`** operational shell (`nethsec-pa200/files/usr/bin/pa200-cli`) + PA-200 Wi-Fi/USB/LXC/SQM extras (`pa200-extras.conf`). |
| **PA-200 Hardware Telemetry & USB Provisioning (`v0.3.0`)** | Standard `inputs.ethtool` logs unsupported errors on Octeon NICs; no USB hotplug upgrade | Excludes `mgmt*`/`lan*` from `inputs.ethtool` in `os.conf`, adds `/usr/libexec/telegraf-pa200-hwmon` (`W83792G` + `jc42` → VictoriaMetrics), adds SHA256+marker-gated **`pa200-usb-provision`**, hybrid USB RootFS (`--root`), and compact **TFTP+USB RAM Installer** (`installer-initramfs.elf`). |

---

## 6. Verified Live Hardware Runtime Results (`v0.2.0` & `v0.1.0`)

Captured live from real PA-200 hardware running **`v0.2.0`** ([logs/v0.2.0_live_verification.txt](../logs/v0.2.0_live_verification.txt)) and **`v0.1.0`** ([logs/bootlog.txt](../logs/bootlog.txt) & [logs/ssh_log.txt](../logs/ssh_log.txt)):
* **Kernel & SMP:** `Linux 6.12.94 mips64` (`GCC 14.3.0`), `smp: Brought up 1 node, 2 CPUs` (both CN6320 cores active).
* **Memory:** `8,334,413,824` bytes total (~8 GB ECC DDR3 auto-detected via `mem=0`), **`~285 MiB` used / `~7.5 GiB` available** with full NethSecurity `8.8.1` + `VictoriaMetrics` + `vmalert` + `Telegraf` + `FRR 10.4.1` + `Qosify` + `Netifyd` running!
* **Storage:** `298 MiB` used out of `14.4 GiB` (`2%`) on the 16 GB SATA SSD.
* **Services Verified Running (`status: ok`):** `ns-api-server`, `nginx`, `uwsgi`, `dropbear`, `dnsmasq`, `mwan3`, `rsyslog`, `telegraf`, `victoria-metrics` (pure-Go MIPS64, started in `0.297s` at `127.0.0.1:8428`) + `vmalert`, `qosify`, `netifyd` (`ns.netifyd status` → `200 OK` with Agent UUID, zero respawn loops), `frr` (FRRouting `10.4.1`), `pa200-fancontrol` (`mode=auto, fan1_mode=always`).
* **Hardware Verified:** `W83792G` (`0-002c`), dual `jc42` DDR3 sensors, EDAC `octeon-lmc` (clean, no `grain` stack traces), all 11 CPLD LEDs, all 5 RJ-45 ports with factory MACs (`mgmt0`, `lan0` WAN @ `1000 Mbps`, `lan1`–`lan3`), Intel Centrino 6205 Mini-PCIe (`01:00.0`), SiI3132 SATA II (`02:00.0`), USB 2.0 EHCI/OHCI.

---

## 7. Known Limitations & Points of Attention

1. **Netifyd Open-Source v4.4.7 vs Proprietary v5 Plugins:**
   * NethSecurity's commercial `libnetify-proc-flow-actions.so` (L7 DPI blocking rules) is only distributed as a closed-source `x86_64` binary. Our port compiles open-source `netifyd 4.4.7` natively for MIPS64 and (since `v0.1.1`/`v0.2.0`) patches `ns-api/files/ns.netifyd` so Netify Informatics status/enable/disable works cleanly without `Ubus request failed`.
2. **`ns-monitoring` (`ns-flows`) Disabled on MIPS64 in `v0.2.0`:**
   * Upstream NethSecurity `8.8.1` updated `ns-monitoring` (`v1.2.1`) to depend on `modernc.org/sqlite` (`modernc.org/libc@v1.73.0`), which currently lacks `linux_mips64` Go source files. Metrics and telemetry are handled natively by **`telegraf 1.39.1`**, **`victoria-metrics 1.146.0`**, and **`netdata`**.
3. **Snort 3.10 Performance & Default State:**
   * Snort 3.10 runs natively on MIPS64 without Vectorscan (using LuaJIT + gperftools + AC-BNFA/PCRE2). It is installed and ready (`stopped` by default until rules and interfaces are enabled in NethSecurity UI). Keep active rulesets moderate for the dual-core 800 MHz CN6320 CPU.
4. **Hardware Revisions & U-Boot Compatibility:**
   * Verified on **MERLIN rev 1.0**, **CN6320-AAP pass 2.2**, **U-Boot 4.1.6.0-7** (Apr 2012). Newer PA-200 revisions (`MERLIN` rev 2.0 / `CN6220` / `U-Boot 8.x`) have not yet been tested — always use a spare SSD first.
5. **Do NOT Probe I2C-0 Address `0x61`:**
   * Probing `0x61` on I2C bus 0 with `i2cget`/`i2cdump` wedges SDA low until a physical power cycle.
6. **Expected / Harmless Log Messages:**
   * `** Bad partition - ide 2:6 **` in U-Boot is expected and triggers the automatic fallback to `ide 2:1`.
   * `jc42` `ALARM (HIGH, CRIT)` with `high = +0.0°C` is normal because stock U-Boot leaves the DIMM sensor threshold registers at `0°C` (~46°C is normal operating temperature).
   * `iwlwifi 0000:01:00.0: pci_enable_msi failed - -89` is benign — `iwlwifi` cleanly falls back to legacy INTx on Octeon PCIe.
   * `EDAC MC0: 1 CE ...` logs real ECC memory correction events on aged/upgraded DDR3 DIMMs (kept clean without kernel stack traces thanks to patch `412`). If you see frequent `UE` (uncorrectable) events on an upgraded DIMM, reseat or replace that DDR3 stick.
   * **USB Boot vs Provisioning:** Stock `U-Boot 4.1.6.0-7` does not initialize USB at boot time (`kld` loads only from SATA `ide 2:1` or TFTP via `tftpboot`). However, all USB 2.0 (`cavium,octeon-6335-uctl`, `ehci-platform`, `ohci-platform`, `usb-storage`) and filesystem (`ext4`, `vfat`) drivers are built directly into our Linux `6.12` kernel (`=y`), enabling three USB workflows in `v0.3.0`: (1) Plug-and-Provision verified `sysupgrade` via USB (`pa200-usb-provision`), (2) No-Chassis-Open TFTP+USB/HTTP RAM Installer (`installer-initramfs.elf` + `pa200-install`), and (3) Hybrid Kernel-on-SSD + RootFS-on-USB (`flash_pa200_ssd.sh --root PARTUUID=...`).
7. **Custom Kernel `apk` Packages (`kmod-*`):**
   * Pure userspace `mips64_octeonplus` packages install normally via `apk`. Extra kernel modules (`kmod-*`) must match this custom kernel's vermagic — add them via `make menuconfig && make build`.
8. **Initramfs Image Disabled:**
   * Because the full NethSecurity rootfs is ~250+ MiB uncompressed, an `initramfs` image would exceed the 128 MiB classic `ext3` `/boot` partition. Normal boot uses the 13 MiB `vmlinux.elf` (`/boot/vmlinux.oct2-mp`) + `/dev/sda2` `ext4`, so `CONFIG_TARGET_ROOTFS_INITRAMFS` is disabled in `v0.2.0` to speed up builds and save disk space.
