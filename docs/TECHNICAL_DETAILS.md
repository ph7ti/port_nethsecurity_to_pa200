# Technical Details: Porting OpenWrt 24.10.5 & NethSecurity 8.7.2 to the Palo Alto PA-200

> [Back to README](../README.md) | [Hardware Findings](HARDWARE_FINDINGS.md) | [Notes for Other Ports](NOTES_FOR_OTHER_PORTS.md)

This document explains every engineering decision, kernel patch, Device Tree node, bootloader mechanism, and NethSecurity build adaptation required to run **NethSecurity 8.7.2 (OpenWrt `v24.10.5` / Linux `6.6.119`)** on the **Palo Alto Networks PA-200** (`MERLIN` rev `1.0`, Cavium OCTEON II `CN6320-AAP` pass 2.2, MIPS64 Big-Endian).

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

Stock U-Boot passes four parameters that break mainline Linux 6.6:
* `root=/dev/sda1` (our rootfs is on `/dev/sda2`)
* `init=/sbin/init_single_core` (absent in OpenWrt)
* `quiet` (suppresses serial console output)
* **`mem=2560` (unitless!)** — Cavium's 2.6.32 SDK treated unitless `mem=2560` as **2560 MiB**; mainline Linux 6.6 (`memparse()`) interprets it as **2560 bytes**, causing an immediate early `Kernel panic: early_init_dt_alloc_memory_arch`.

### The Fix (`pa200/paloalto-pa200-openwrt-24.10.patch` → `120-cmdline-hack.patch`)
Leaving `mem=4096M` or `mem=8192M` in `arcs_cmdline` also triggers generic MIPS `early_parse_mem()`, which clobbers Octeon's `cvmx_bootmem` map (`Incompatible bootmem descriptor version: 0.0`). Therefore `octeon_use_image_cmdline()` was extended to:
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

Built on Linux 6.6's `/include/ "octeon_3xxx.dtsi"` and embedded into the kernel ELF `.appended_dtb` section (`CONFIG_MIPS_ELF_APPENDED_DTB=y` + `append-dtb-elf`):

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

* **Built-in (`=y`) hardware drivers (`config-6.6`):** `CONFIG_SATA_SIL24=y` (PCIe Silicon Image SiI3132 SATA II — **not AHCI**), `CONFIG_MARVELL_PHY=y`, `CONFIG_BROADCOM_PHY=y`, `CONFIG_BCM_NET_PHYLIB=y`, `CONFIG_RTC_DRV_X1205=y`, `CONFIG_SENSORS_W83792D=y`, `CONFIG_SENSORS_JC42=y`, `CONFIG_SENSORS_LM75=y`, `CONFIG_I2C_CHARDEV=y`.
* **Power & Idle Tuning (`config-6.6`):** `# CONFIG_OCTEON_ILM is not set` (eliminates 1,000 IRQ/s idle wakeups), `CONFIG_NO_HZ_IDLE=y` (tickless idle), `CONFIG_PCIEASPM_POWERSAVE=y`.
* **Dual-Core SMP & CPLD 11-LED Driver ([410-pa200-smp-and-bootbus.patch](../pa200/files/target/linux/octeon/patches-6.6/410-pa200-smp-and-bootbus.patch)):**
  * Merges `octeon_boot_desc_ptr->core_mask` into `sysinfo->core_mask.coremask_bitmap[0]` so both CN6320 cores (`0-1`) come online (`smp: Brought up 1 node, 2 CPUs`).
  * Maps the Lattice `LCMXO640C` CPLD on Bootbus CS2 (`0x1b040000`, 8-bit) and exposes all 11 front-panel LEDs as `/sys/class/leds/pa200:*` while protecting `RESET_CTRL` (offset 2) and `PW_SHUTDOWN` (offset 6).
* **Variable Fan PWM Pre-Scale ([411-pa200-w83792d-pwm-prescale.patch](../pa200/files/target/linux/octeon/patches-6.6/411-pa200-w83792d-pwm-prescale.patch)):**
  * Writes `0x82 = 0xff` (~23 Hz low-frequency PWM) on `paloalto,pa-200`, unlocking quiet variable speed (~2,678–4,115 RPM) on `FAN2` instead of the stock U-Boot ~1.5 kHz full-speed lock; paired with `pa200-fancontrol` (which also unlocks auxiliary `FAN1` via DC mode `pwm1_mode = 0`).
* **ECC DDR3 EDAC Fix ([412-pa200-edac-lmc-grain.patch](../pa200/files/target/linux/octeon/patches-6.6/412-pa200-edac-lmc-grain.patch)):**
  * Initializes `mci->dimms[0]->grain = 8` (64-bit ECC bus width) to prevent Linux 6.6 `WARN_ON_ONCE(!e->grain)` stack traces on corrected ECC events.
* **OpenWrt Board Support:**
  * `01_sysinfo`: avoids `CVMX_BOARD_TYPE_MERLIN` / `UBNT_E200` enum collision via Device Tree compatible string (`paloalto,pa-200`).
  * `01_network`: assigns `mgmt0 lan1 lan2 lan3` to `lan` (`br-lan`, `192.168.1.1`) and `lan0` to `wan` (DHCP).
  * `01_leds` + `99-pa200-init`: switches `STATUS` LED to solid green after boot, enables `pa200-fancontrol`, and pins `opkg flag hold base-files`.
  * `lib/upgrade/platform.sh`: enables `sysupgrade` on `paloalto,pa-200` (writes kernel to `/dev/sda1` `/boot/vmlinux.oct2-mp` and rootfs to `/dev/sda2`).

---

## 5. Porting NethSecurity 8.7.2 from `x86_64` to PA-200 (`mips64_octeonplus`)

Upstream **NethSecurity 8.7.2** targets OpenWrt **`v24.10.5`** on **`x86_64`** inside a Podman container. To run natively and cleanly on the PA-200 (MIPS64 Big-Endian), [scripts/build_nethsec_pa200.sh](../scripts/build_nethsec_pa200.sh) and [nethsec-pa200/](../nethsec-pa200/) perform the following adaptations:

| Component | Upstream NethSecurity 8.7.2 (`x86_64`) | PA-200 Port Adaptation (`mips64_octeonplus`) |
| :--- | :--- | :--- |
| **Target & Image Format** | `x86/64`, SquashFS + GRUB EFI (`images.conf`) | `octeon/generic/paloalto_pa200`, `EXT4FS=y`, `TARGZ=y`, `PARTSIZE=512`, `SQUASHFS=n`, `GRUB_IMAGES=n` (`pa200.target.conf`). |
| **Netifyd (DPI)** | `nspackages/netifyd` downloads closed-source prebuilt v5.2.6 binaries + plugins from `updates.nethsecurity.nethserver.org` (**HTTP 404 on MIPS64/ARM**) | Removes `nspackages/netifyd` override so OpenWrt compiles open-source **`netifyd 4.4.7`** from `feeds/packages/net/netifyd` natively for MIPS64; `99-pa200-nethsec-init` configures `/var/run/netifyd/netifyd.sock` and symlinks `/etc/netifyd/*`. |
| **Snort 3 (IDS/IPS)** | Enables `CONFIG_PACKAGE_hyperscan-runtime=y` (`@TARGET_x86_64` SIMD-only) | Disables `hyperscan-runtime` (`pa200-overrides.conf`); Snort 3's Makefile automatically sets `-DENABLE_HYPERSCAN=OFF` and compiles natively for MIPS64 with **LuaJIT** + **gperftools** + **libunwind** + **libdaq3** + **nft-queue**. |
| **Qosify (eBPF + CAKE)** | Sets `CONFIG_BPF_TOOLCHAIN_BUILD_LLVM=y` (builds full LLVM from source: ~15 GB disk + ~45 min) | Downloads official OpenWrt `v24.10.5` prebuilt **`llvm-bpf-18.1.7.Linux-x86_64.tar.zst`** (44.7 MB) into `llvm-bpf/` and sets `CONFIG_BPF_TOOLCHAIN_PREBUILT=y` + `CONFIG_USE_LLVM_PREBUILT=y`. Verified running live on PA-200! |
| **NethSecurity Web UI (`ns-ui`)** | Depends on OpenWrt `node/host` (compiles Node.js 20 C++/V8 from source: ~4.5 GB + ~35 min) | Downloads official prebuilt **Node.js v20.19.0 Linux x64** binary (24.7 MB) into `.host-tools/` and builds the identical `PKGARCH:=all` Vue bundle (`/www-ns`) in seconds. |
| **Go Services (`ns-api-server`, `ns-monitoring`)** | `GO_ARCH_DEPENDS` | Go natively supports `GOARCH=mips64` (Big-Endian) — both `nethsecurity-api` and `ns-flows` cross-compile cleanly and run live on PA-200! |
| **`ns-plug` (`distfeed-setup`, `ns-download`)** | Hardcoded `x86/64` and `x86_64` repo paths & EFI image filename | Patched to use `$OPENWRT_BOARD` (`octeon/generic`) and `$OPENWRT_ARCH` (`mips64_octeonplus`) plus PA-200 `ext4-sysupgrade.tar.gz` naming so `opkg` never pulls x86 binaries. |
| **`ns-storage` & `ns-dpi/70dpi`** | Assumes SquashFS `/rom` mount | Patched to fall back to root mount `/` (`findmnt`/`lsblk`) on writable `ext4` rootfs. |
| **x86 PCIe NICs & VM Tools** | `network_cards.conf` (`bnx2x`, `i40e`, `vmxnet3`, `e100`, `8139`), `vmware.conf`, `qemu.conf` | Excluded via `build_nethsec_pa200.sh` and `pa200-overrides.conf`. |
| **Build Host Footprint** | Container paths `/home/buildbot/openwrt/*` + `ccache` | Native host build with `CONFIG_DEVEL=y` + `CONFIG_AUTOREMOVE=y`, no `ccache`, clean relative paths (~8–10 GB peak disk). |
| **"VyOS-like" Routing & CLI** | Not included by default | Adds **FRRouting 10.2.1** (`zebra`, `staticd`, `bgpd`, `ospfd`, `ospf6d`, `ripd`, `bfdd`, `watchfrr`, `vtysh`) + **`pa200-cli`** operational shell (`nethsec-pa200/files/usr/bin/pa200-cli`) + PA-200 Wi-Fi/USB/LXC/SQM extras (`pa200-extras.conf`). |

---

## 6. Verified First-Boot Runtime Results (`v0.1.0`)

Captured from real PA-200 hardware ([logs/bootlog.txt](../logs/bootlog.txt) & [logs/ssh_log.txt](../logs/ssh_log.txt)):
* **Kernel & SMP:** `Linux 6.6.119 mips64`, `CPUs Online: 0-1` (both CN6320 cores active).
* **Memory:** `8,139,056 KiB` total (auto-detected via `mem=0`), **`216 MiB` used / `7.8 GiB` available** with full NethSecurity + FRR + Qosify + Netdata running!
* **Storage:** `260.9 MiB` used out of `14.4 GiB` (`2%`) on the stock 16 GB Virtium SATA SSD.
* **Services Verified Running:** `nginx`, `uwsgi`, `ns-api-server`, `rpcd`, `dnsmasq`, `dropbear`, `pa200-fancontrol`, `frr` (FRRouting 10.2.1 + `vtysh`), `qosify`, `dpireport`, `mwan3`, `netdata`, `rsyslog`.
* **Hardware Verified:** `W83792G` (`fan2: 2678 RPM`, `temp1: +51.0°C`), dual `jc42` DDR3 sensors (`+46.2°C` / `+46.5°C`), all 11 CPLD LEDs (`power`, `status`, `fan`, `temp` green), Intel Centrino 6205 Mini-PCIe (`01:00.0`), SiI3132 SATA II (`02:00.0`), USB 2.0 EHCI/OHCI.

---

## 7. Known Limitations & Points of Attention

1. **Netifyd Open-Source v4.4.7 vs Proprietary v5 Plugins (`v0.1.0`):**
   * NethSecurity's commercial `libnetify-proc-flow-actions.so` (L7 DPI blocking rules) is only distributed as a closed-source `x86_64` binary. Our port compiles open-source `netifyd 4.4.7` natively for MIPS64.
   * **Observed in `v0.1.0` boot logs:** `netifyd` may respawn repeatedly under `procd` (logging `br-lan`/`lan0: entered/left promiscuous mode` every ~6 seconds in `dmesg`) if v5-style NethSecurity options conflict with v4.4.7. Workaround until tuned: configure explicit interfaces in `/etc/config/netifyd` or disable it cleanly with `/etc/init.d/netifyd disable && /etc/init.d/netifyd stop`.
2. **Snort 3 Performance & Default State:**
   * Snort 3 runs natively on MIPS64 without Hyperscan (using LuaJIT + AC-BNFA/PCRE2). It is installed and ready (`stopped` by default until rules and interfaces are enabled in NethSecurity UI). Keep active rulesets moderate for the dual-core 800 MHz CN6320 CPU.
3. **`firewall` / `frr` Status Output in Prebuilt `v0.1.0` `pa200-cli`:**
   * `firewall4` is a one-shot `nftables` loader (not a background daemon), so `pa200-cli show services` in the `v0.1.0` binary prints `firewall: stopped` even though `nftables` rules are active (`nft list ruleset` confirms active rules), and `/etc/init.d/frr running` prints FRR's usage text. Both are already fixed in this repository's `nethsec-pa200/files/usr/bin/pa200-cli` for subsequent builds.
4. **Hardware Revisions & U-Boot Compatibility:**
   * Verified on **MERLIN rev 1.0**, **CN6320-AAP pass 2.2**, **U-Boot 4.1.6.0-7** (Apr 2012). Newer PA-200 revisions (`MERLIN` rev 2.0 / `CN6220` / `U-Boot 8.x`) have not yet been tested — always use a spare SSD first.
5. **Do NOT Probe I2C-0 Address `0x61`:**
   * Probing `0x61` on I2C bus 0 with `i2cget`/`i2cdump` wedges SDA low until a physical power cycle.
6. **Expected / Harmless Log Messages:**
   * `** Bad partition - ide 2:6 **` in U-Boot is expected and triggers the automatic fallback to `ide 2:1`.
   * `jc42` `ALARM (HIGH, CRIT)` with `high = +0.0°C` is normal because stock U-Boot leaves the DIMM sensor threshold registers at `0°C` (~46°C is normal operating temperature).
   * `iwlwifi 0000:01:00.0: pci_enable_msi failed - -89` is benign — `iwlwifi` cleanly falls back to legacy INTx on Octeon PCIe.
   * `EDAC MC0: 1 CE ...` logs real ECC memory correction events on aged/upgraded DDR3 DIMMs (kept clean without kernel stack traces thanks to patch `412`). If you see frequent `UE` (uncorrectable) events on an upgraded DIMM, reseat or replace that DDR3 stick.
7. **Custom Kernel `opkg` Packages (`kmod-*`):**
   * Pure userspace `mips64_octeonplus` packages install normally via `opkg`. Extra kernel modules (`kmod-*`) must match this custom kernel's vermagic — add them via `make menuconfig && make build`.
8. **Initramfs Image Size:**
   * Because the full NethSecurity rootfs is ~259 MiB, the optional `initramfs-kernel.bin` (~248 MiB) exceeds the 128 MiB classic `ext3` `/boot` partition. Normal boot uses the 13 MiB `vmlinux.elf` (`/boot/vmlinux.oct2-mp`) + `/dev/sda2` `ext4`, and `scripts/flash_pa200_ssd.sh` automatically skips `initramfs` when it exceeds `/boot` capacity.
