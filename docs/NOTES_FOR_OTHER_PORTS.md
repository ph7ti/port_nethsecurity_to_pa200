# Notes & Lessons for Other OpenWrt / NethSecurity Appliance Ports

> [Back to README](../README.md) | [Technical Details](TECHNICAL_DETAILS.md) | [Hardware Findings](HARDWARE_FINDINGS.md)

If you are porting **OpenWrt 24.10 / 25.12** or **NethSecurity 8.x** to another retired **Cavium OCTEON / MIPS64 / ARM64** enterprise firewall appliance (e.g., Palo Alto PA-220/PA-500, Cisco/Viptela, Juniper, Fortinet, Riverbed, or ODM appliances), these hard-won lessons can save days of trial and error.

---

## 1. Porting NethSecurity 8.x to Non-x86 Architectures (`mips64`, `aarch64`, `arm`)

NethSecurity is built directly on OpenWrt, so ~95% of its stack (`ns-ui`, `ns-api`, `python3-nethsec`, Go daemons `ns-api-server`, `telegraf`, `victoria-metrics`, `firewall4`, `mwan3`, `banip`, `adblock`, `nginx`, `keepalived`, `strongswan`, `rsyslog`, `netdata`) is **completely portable** to non-x86 architectures — once you address these `x86_64` assumptions:

1. **Prebuilt Binary Trap in `packages/netifyd`:**
   * NethSecurity 8.7.x / 8.8.x's `packages/netifyd/Makefile` does **not** compile Netifyd from source — it downloads prebuilt `x86_64` binaries (`netifyd 5.x` + proprietary plugins) from `updates.nethsecurity.nethserver.org`, which returns HTTP 404 on `mips64`/`aarch64`/`arm`.
   * **Fix:** Delete `nspackages/netifyd` before `./scripts/feeds install -a` so OpenWrt falls back to compiling open-source `feeds/packages/net/netifyd` (`4.4.7`) from source for your target CPU, and patch `ns-api/files/ns.netifyd` to accept `/etc/netify.d/agent.uuid` and `enable_sink` (v4/v5 compatibility).
   * **Caveat:** Open-source Netifyd v5.2.x moved even the socket sink out into closed-source plugins and references private GitLab `m4`/`automake` submodules; OpenWrt's official `netifyd 4.4.7` tarball is self-contained and has the UNIX JSON socket built in.
2. **Hyperscan (8.7.x) / Vectorscan (8.8.x) in `config/snort3.conf`:**
   * `hyperscan-runtime` (8.7.x) is `x86_64`-only, and `vectorscan` (8.8.x) is `x86_64`/`ARM64`/`PPC` SIMD-only (no `mips64`). However, NethSecurity's `packages/snort3/Makefile` treats both as optional, and **LuaJIT supports `mips64`, `aarch64`, and `arm`**. Simply unset `CONFIG_PACKAGE_hyperscan-runtime` / `CONFIG_PACKAGE_vectorscan` and Snort 3 compiles natively!
3. **Pure-Go `zstd` for `victoria-metrics` & `victoria-logs` on MIPS64 (8.8.x):**
   * In NethSecurity 8.8.x, `victoria-metrics` and `victoria-logs` link `valyala/gozstd` via CGO, which only ships prebuilt static `libzstd_linux_*.a` libraries for `amd64`/`arm64`/`ppc64le`/`386`/`arm` — failing to link on `mips64`.
   * **Fix:** Set `GO_PKG_BUILD_VARS += CGO_ENABLED=0` and clear `GO_PKG_DEFAULT_LDFLAGS:=` in both package Makefiles; VictoriaMetrics' own `lib/encoding/zstd` build tags automatically fall back to pure-Go `klauspost/compress/zstd` and emit clean static `mips64` binaries!
4. **`modernc.org/libc` in `ns-monitoring` (`ns-flows`) on MIPS64 (8.8.x):**
   * NethSecurity 8.8.1's `ns-monitoring v1.2.1` depends on `modernc.org/sqlite` (`modernc.org/libc@v1.73.0`), which supports `amd64`/`arm64`/`arm`/`riscv64`/`loong64` but has no `linux_mips64` generated files. Disable `CONFIG_PACKAGE_ns-monitoring` on `mips64` (while keeping `telegraf` + `victoria-metrics` + `netdata`).
5. **Avoid Compiling LLVM (15 GB) and Node.js (4.5 GB) on Modest Build Hosts:**
   * Upstream `config/qosify.conf` forces `CONFIG_BPF_TOOLCHAIN_BUILD_LLVM=y`, which builds LLVM from scratch (~45 min, ~15 GB). Instead, download OpenWrt's official prebuilt `llvm-bpf-<ver>.Linux-x86_64.tar.zst` (~45 MB; `18.1.7` on `24.10.5`, `21.1.6` on `25.12.5`) into `openwrt/llvm-bpf/` and set `CONFIG_BPF_TOOLCHAIN_PREBUILT=y`.
   * Upstream `packages/ns-ui/Makefile` pulls `PKG_BUILD_DEPENDS:=node/host`, compiling V8/Node from C++. Because `ns-ui` is `PKGARCH:=all` (pure Vue/Vite static bundle), using an official prebuilt Linux x64 Node.js binary (`v20.19.0` for 8.7.x, `v22.23.5` for 8.8.x) in `PATH` produces the exact same `/www-ns` output in seconds.
   * Enable `CONFIG_DEVEL=y` + `CONFIG_AUTOREMOVE=y` and disable `CONFIG_CCACHE` and `CONFIG_IB` (`image_builder.conf`) to keep peak build disk usage modest.
6. **Hardcoded `x86_64` in `ns-plug` & SquashFS `/rom` in `ns-storage`:**
   * On 8.7.x (`opkg`), `packages/ns-plug/files/distfeed-setup` hardcodes `x86/64` and `x86_64` (fixed upstream in 8.8.1 `apk`!). On both 8.7.x and 8.8.x, `packages/ns-storage/files/*` and `packages/ns-dpi/files/70dpi` assume a SquashFS `/rom` mount — add a fallback to `/` when booting from a writable `ext4` rootfs.
7. **Alignment with OpenWrt Versions:**
   * NethSecurity **`8.7.2`** tracks **OpenWrt `v24.10.5`** (Linux 6.6 / `opkg`).
   * NethSecurity **`8.8.1`** tracks **OpenWrt `v25.12.5`** (Linux 6.12 / `apk`). Match your hardware port's OpenWrt branch to the corresponding NethSecurity release tag — and note that Linux 6.12 replaced `strlcpy()` with `strscpy()` in kernel patches!
8. **Hardware Model Detection Works Automatically:**
   * `ns-api/files/ns.dashboard` already checks `/sys/firmware/devicetree/base/model` whenever DMI/SMBIOS is absent, so your Device Tree `model = "..."` shows up cleanly in the NethSecurity dashboard with zero UI patching.

---

## 2. Never Touch U-Boot Flash Unless Truly Necessary

* Always inspect the stock disk **read-only** first (`mount -o ro,noload /dev/sdXN ...`) on a Linux host.
* Run `strings` on `/boot/u-boot*.bin` to extract default `bootcmd`, fallback partition paths, and signature checks, and `readelf -h -l` on stock `vmlinux` to verify ELF load address and endianness.
* Leverage vendor fallback paths on a **spare disk** (like `ide 2:6` → `ide 2:1 /boot/vmlinux.oct2-mp` on PA-200) for zero-brick, instantly reversible testing, and omit/disable the boot NOR flash node in your DTS so Linux cannot accidentally erase U-Boot.

---

## 3. Classic Cavium Octeon + Legacy U-Boot Pitfalls on Linux 6.x

| Pitfall | Symptom | Solution |
| :--- | :--- | :--- |
| **Unitless `mem=2560` & `mem=` in `arcs_cmdline`** | `Kernel panic: early_init_dt_alloc_memory_arch` OR `Incompatible bootmem descriptor version: 0.0` | Parse `mem=` into `max_memory` (`mem=0` → `ULLONG_MAX`) and **strip `mem=...` from `arcs_cmdline`** via `memmove()` in `arch/mips/cavium-octeon/setup.c`. |
| **Only 1 of N cores online** | `smp: Brought up 1 CPU` even with U-Boot `coremask: 0x3` | Merge `octeon_boot_desc_ptr->core_mask` into `sysinfo->core_mask.coremask_bitmap[0]`. |
| **Undocumented Bootbus CPLD address** | Need LED/status registers without touching CS0 NOR flash | Read `CVMX_MIO_BOOT_REG_CFGX(0..7)` CSRs (`base = cfg.s.base << 16`) during kernel init. |
| **3-wire fan stuck at 100% on Winbond `W83792G`** | Changing `pwm2` leaves fan at ~4,100 RPM | Set PWM pre-scale `0x82 = 0xff` (~23 Hz) for `FAN2`; check DC mode (`pwm1_mode = 0`) for secondary headers. |
| **1,000 IRQ/s idle wakeups (`oct_ilm`)** | High idle power & heat | Disable `CONFIG_OCTEON_ILM`, enable `CONFIG_NO_HZ_IDLE=y` and `CONFIG_PCIEASPM_POWERSAVE=y`. |
| **EDAC `WARN_ON_ONCE(!e->grain)` spam** | Kernel stack trace on first ECC single-bit correction | Set `mci->dimms[0]->grain = 8` in `drivers/edac/octeon_edac-lmc.c`. |
| **U-Boot 2012 `ext2load` vs `ext4`** | Boot read failure | Keep `/boot` on classic `ext3` (`-I 128 -O ^extent,^64bit,^metadata_csum`) ≤ 2 GiB and put rootfs on `ext4` partition 2. |
| **Missing `/aliases` in custom DTS** | Random MACs on every boot | Include `local-mac-address = [ 00 00 00 00 00 00 ];` and `/aliases { mix0 = &mix0; pip = &pip; };`. |
| **`CVMX_BOARD_TYPE` enum collisions** | Wrong board name in `01_sysinfo` | Guard on `/sys/firmware/devicetree/base/compatible` before falling back to `cpuinfo`. |

---

## 4. Ideas for Community Contributions

* **Enable `ns-monitoring` (`ns-flows`) on MIPS64** once upstream `modernc.org/libc` adds `linux_mips64` support (or by switching its SQLite backend to CGO `libsqlite3`).
* **Test on PA-200 rev 2.0 (`CN6220` / `U-Boot 8.x`)** and submit findings via GitHub Issues or Pull Requests.
* **Port this recipe to PA-220 / PA-500** or other Cavium OCTEON / ARM64 firewalls using NethSecurity 8.8.1 + OpenWrt 25.12.5!
