# NethSecurity 8.8.1 (OpenWrt 25.12.5) for Palo Alto Networks PA-200

> **Languages / Idiomas:** **English** ([Full Guide](docs/en/GUIDE.md)) | [Português (Guia Completo)](docs/pt/GUIA.md) | [Español (Guía Completa)](docs/es/GUIA.md)

[![Project Version](https://img.shields.io/badge/Release-v0.3.1-brightgreen.svg)](https://github.com/ph7ti/port_nethsecurity_to_pa200/releases/tag/v0.3.1)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![NethSecurity](https://img.shields.io/badge/NethSecurity-8.8.1%20%2F%20OpenWrt%2025.12.5-00B5E2.svg)](https://github.com/NethServer/nethsecurity)
[![Target](https://img.shields.io/badge/Target-octeon%20(MIPS64)-orange.svg)](nethsec-pa200/)

Turn retired **Palo Alto Networks PA-200** enterprise firewalls into a modern, open-source **"VyOS-like" enterprise Linux firewall & router** powered by **[NethSecurity 8.8.1](https://github.com/NethServer/nethsecurity)** (**OpenWrt `v25.12.5` / Linux `6.12.94` / `apk`**) and **FRRouting 10.4.1** — **without modifying the stock U-Boot NOR flash** (zero brick risk, instant revert by swapping back the original SSD).

Built on top of the hardware bring-up from **[`ph7ti/port_openwrt_to_pa200`](https://github.com/ph7ti/port_openwrt_to_pa200)** and verified live on real PA-200 hardware ([bootlog.txt](logs/bootlog.txt) · [ssh_log.txt](logs/ssh_log.txt)).

---

## Highlights

* **Zero U-Boot Flash Modification (Zero Brick Risk):** Uses the stock PanOS U-Boot automatic fallback (`ide 2:1 /boot/vmlinux.oct2-mp`) on a spare 2.5" SATA SSD. Reinstalling the original Virtium SSD restores stock PAN-OS immediately.
* **NethSecurity 8.8.1 Enterprise Firewall Stack (MIPS64 Native / `apk`):**
  * Modern **NethSecurity Web UI (`ns-ui 2.29.1`)** (`https://192.168.1.1` and `:9090`), **`ns-api 3.11.3`**, Go-based **`ns-api-server 1.6.0`**, **`telegraf 1.39.1`** (with native PA-200 thermal/fan `hwmon` telemetry & clean Octeon `ethtool` exclusions), and **`victoria-metrics 1.146.0`** (pure-Go `CGO_ENABLED=0` `zstd`) compiled natively for `mips64_octeonplus`.
  * **Firewall (`firewall4`/nftables)** with Zones & Objects, **Multi-WAN (`mwan3`)**, **Threat Shield** (`banip` + `adblock`), **Reverse Proxy (`nginx-ssl`)**, **Active/Passive HA (`keepalived` + `conntrackd`)**, **WireGuard**, **OpenVPN 2.7**, **IPsec (StrongSwan 6.0)**, **ACME / Let's Encrypt**, **DDNS**, **SNMP**, **`rsyslog`**, **`netdata`**, and **LuCI**.
* **"VyOS-like" Dynamic Routing & Operational CLI:**
  * **FRRouting 10.4.1** (`zebra`, `staticd`, `bgpd`, `ospfd`, `ospf6d`, `ripd`, `bfdd`, `watchfrr`) with full interactive **`vtysh`** CLI.
  * Built-in **`pa200-cli`** operational wrapper (`show system`, `show hardware`, `show interfaces`, `show ip route`, `show bgp`, `show ospf`, `show firewall`, `show vpn`, `show services`, `show dpi`, `show qos`, `show usb`, `usb-upgrade`, `configure-routing`, `api`).
* **USB Provisioning, Hybrid USB RootFS & No-Chassis-Open TFTP RAM Installer (New in `v0.3.0`):**
  * **Plug-and-Provision USB Auto-Upgrade (`pa200-usb-provision`):** Plug a prepared USB stick (`SHA256SUMS` + `PA200-AUTO-UPGRADE` marker) into the front USB port for automatic SHA256 + `gzip` + `sysupgrade -T` verified upgrades with front-panel CPLD LED feedback and auto-disarm (no upgrade loops).
  * **No-Chassis-Open TFTP + USB / HTTP RAM Installer (`installer-initramfs.elf` + `pa200-install`):** Boot a compact RAM installer from U-Boot via TFTP (`tftpboot 0x20000000 ...; bootoctlinux 0x20000000`), optionally back up the original PAN-OS SSD straight to USB, and install NethSecurity onto `/dev/sda` without opening the chassis!
  * **Hybrid USB RootFS Boot:** All USB 2.0 (`ehci-platform`, `ohci-platform`, `usb-storage`) & `ext4`/`vfat` drivers are built into the PA-200 Linux `6.12` kernel (`=y`) — keep `/boot/vmlinux.oct2-mp` on `/dev/sda1` and run `/` off an external USB drive via `prepare_pa200_usb.sh ... rootfs` + `flash_pa200_ssd.sh --root PARTUUID=...`.
* **IPS/IDS, eBPF QoS & Open-Source DPI on MIPS64:**
  * **Snort 3.10** compiled natively for MIPS64 with **LuaJIT**, **gperftools**, and AC-BNFA/PCRE2 (with x86/ARM SIMD-only `vectorscan` cleanly disabled).
  * **Qosify (eBPF + CAKE)** compiled using OpenWrt 25.12.5 prebuilt `llvm-bpf 21.1.6` (plus `sqm-scripts`).
  * **Open-Source Netifyd 4.4.7** compiled natively from source for MIPS64 (replacing NethSecurity's x86_64-only prebuilt binary) with patched `ns.netifyd` v4/v5 compatibility (`/etc/netify.d/agent.uuid` & `enable_sink`) and `/var/run/netifyd/netifyd.sock` integration.
* **Complete PA-200 Hardware Support (Verified on 8 GB Hardware):**
  * **Dual-Core SMP (`0-1`):** Both Cavium OCTEON II **CN6320** cores (2× 800 MHz) active on Linux `6.12.94`.
  * **Full ECC DDR3 RAM Auto-Detect (`mem=0`):** Verified on **8 GB** and compatible with stock **4 GB** units, plus EDAC `grain=8` fix.
  * **Dual-Fan Variable Thermal Control (`pa200-fancontrol`):** Winbond `W83792G` (`0-002c`) + dual DDR3 `jc42` sensors (`~2,678 RPM` quiet idle on `FAN2`; auxiliary `FAN1` near DDR3 slots active by default via `fan1_mode='always'` in DC mode).
  * **11 Native Front-Panel CPLD LEDs (`/sys/class/leds/pa200:*`):** Lattice `LCMXO640C` on Bootbus CS2 (`0x1b040000`).
  * **All 5 RJ-45 Ethernet Ports with Factory MACs:** `mgmt0` (Broadcom BCM5241 10/100) + `lan1`–`lan3` (Marvell 88E1240 Gigabit) → **LAN (`br-lan`, `192.168.1.1`)**; `lan0` (Marvell 88E1240 Gigabit) → **WAN (DHCP)**.
  * **Expansion Ready:** Internal **Mini-PCIe Wi-Fi slot** (verified live with Intel Centrino Advanced-N 6205 + `ath9k`/`ath10k`/`mt76x2` drivers), **USB 2.0** storage/4G-5G tethering/Gigabit WAN/USB-Serial, **LXC container** kernel support, **X1226 RTC**, **Octeon Watchdog**, **Hardware RNG**, and **`sysupgrade`**.

---

## Quick Start

### Option A — Flash Prebuilt Release Binaries (Fastest)

1. Download the `v0.3.1` binaries (`nethsecurity-8.8.1-octeon-generic-paloalto_pa200-vmlinux.elf`, `nethsecurity-8.8.1-octeon-generic-paloalto_pa200-rootfs.tar.gz`, and `SHA256SUMS`) from [GitHub Releases](https://github.com/ph7ti/port_nethsecurity_to_pa200/releases) into `./release/`.
2. Connect a **spare 2.5" SATA SSD** to your Linux PC via SATA or SATA-to-USB and identify its device name (`lsblk`).
3. Flash the SSD (defaults to `auto` RAM detection, working seamlessly on both 4 GB and 8 GB PA-200 units):
   ```bash
   sudo ./scripts/flash_pa200_ssd.sh /dev/sdX
   # Non-interactive examples:
   # sudo ./scripts/flash_pa200_ssd.sh /dev/sdX --ram auto
   # sudo ./scripts/flash_pa200_ssd.sh /dev/sdX --ram 4
   # sudo ./scripts/flash_pa200_ssd.sh /dev/sdX --ram 8
   ```
4. Install the SSD into the PA-200, power it on, and connect to **`MGMT`**, **`lan1`**, **`lan2`**, or **`lan3`**:
   * **NethSecurity Web UI:** `https://192.168.1.1` (or `https://192.168.1.1:9090`)
   * **Default Login:** `root` / `Nethesis,1234` *(change immediately on first login)*
   * **SSH / Routing CLI:** `ssh root@192.168.1.1` → `pa200-cli show system` · `vtysh`
   * **Serial Console:** `9600 8-N-1` (no flow control)

### Option B — Build & Customize from Source

Requires a Linux host (`ext4` filesystem, **~15–20 GB free disk space**; the build automatically uses `CONFIG_AUTOREMOVE=y`, prebuilt OpenWrt `llvm-bpf 21.1.6`, and prebuilt host Node.js 22 to save >18 GB and >1 hour of build time):

```bash
# 1. Install host build dependencies (Debian / Ubuntu)
sudo apt update && sudo apt install -y \
  build-essential flex bison g++ gawk gettext git libncurses-dev \
  libssl-dev python3-setuptools rsync swig unzip zlib1g-dev file \
  wget curl zstd xz-utils

# 2. Clone this repository
git clone https://github.com/ph7ti/port_nethsecurity_to_pa200.git
cd port_nethsecurity_to_pa200

# 3. Prepare, optionally customize with menuconfig, and compile (add -all to also build RAM installer)
make build-all
# Or customize packages first:
# make menuconfig && make build

# 4. Flash the target spare SATA SSD (or prepare USB upgrade/installer/rootfs media)
sudo make flash DEV=/dev/sdX
# sudo make prepare-usb DEV=/dev/sdY MODE=upgrade
# sudo make prepare-usb DEV=/dev/sdY MODE=installer
# sudo make prepare-usb DEV=/dev/sdY MODE=rootfs
```

---

## Documentation Index

| Document | Description |
| :--- | :--- |
| [User Guide (English)](docs/en/GUIDE.md) | Complete step-by-step guide from opening the chassis to NethSecurity Web UI, FRR `vtysh` & reverting |
| [Guia de Uso (Português)](docs/pt/GUIA.md) | Tutorial completo passo a passo em português (abertura do chassi até NethSecurity UI e `vtysh`) |
| [Guía de Uso (Español)](docs/es/GUIA.md) | Guía paso a paso completa en español (apertura del chasis hasta NethSecurity UI y `vtysh`) |
| [Technical Details](docs/TECHNICAL_DETAILS.md) | Full deep dive: OpenWrt 25.12 / Linux 6.12 PA-200 hardware bring-up + NethSecurity 8.8.1 MIPS64 porting & limitations |
| [Hardware Findings](docs/HARDWARE_FINDINGS.md) | Complete motherboard teardown, IC BOM, photos, MDIO/I2C/CPLD/MTD maps, 8 GB RAM & live PA-200 telemetry |
| [Notes for Other Ports](docs/NOTES_FOR_OTHER_PORTS.md) | Reusable lessons for porting OpenWrt 24.10/25.12 and NethSecurity 8.x to non-x86 / Octeon enterprise appliances |

---

## Verified Hardware & Key Caveats (`v0.3.1`)

* **Verified Unit:** Palo Alto Networks **PA-200** — Board `MERLIN` rev `1.0`, SoC `OCTEON CN6320-AAP pass 2.2` (dual-core 800 MHz), `U-Boot 4.1.6.0-7` (Apr 2012), **8 GB ECC DDR3 RAM** (auto-detected via `mem=0`, ~285 MiB used / ~7.5 GiB available with full NethSecurity 8.8.1 + VictoriaMetrics + Telegraf + FRR + Qosify + Netifyd running), Virtium StorFly 16 GB SATA SSD (`298 MB / 14.4 GB` used = 2%), Intel Centrino Advanced-N 6205 Mini-PCIe Wi-Fi. Live `v0.2.0` verification log: [logs/v0.2.0_live_verification.txt](logs/v0.2.0_live_verification.txt) (plus `v0.1.0` serial boot & SSH logs in [logs/bootlog.txt](logs/bootlog.txt) and [logs/ssh_log.txt](logs/ssh_log.txt)).
* **Points of Attention (see [Technical Details](docs/TECHNICAL_DETAILS.md#7-known-limitations--points-of-attention)):**
  1. **Netifyd Open-Source v4.4.7 vs Proprietary v5 Plugins:** NethSecurity's commercial `libnetify-proc-flow-actions.so` (L7 DPI blocking rules) only ships as a closed-source `x86_64` binary. This port compiles open-source `netifyd 4.4.7` natively for MIPS64 and patches `ns.netifyd` for clean Web UI status/toggle compatibility (`/etc/netify.d/agent.uuid` and `enable_sink`).
  2. **`ns-monitoring` (`ns-flows`) on MIPS64 in 8.8.1:** Upstream NethSecurity 8.8.1 added `modernc.org/sqlite` (`modernc.org/libc`), which does not yet ship `linux_mips64` Go bindings. `ns-monitoring` is disabled in `v0.2.0` while **`telegraf 1.39.1`**, **`victoria-metrics 1.146.0`**, and **`netdata`** provide full telemetry and metrics natively on MIPS64.
  3. **Snort 3.10 without Vectorscan:** Vectorscan is `x86_64`/`ARM64`/`PPC` SIMD-only; Snort 3.10 runs natively on MIPS64 via LuaJIT + gperftools + AC-BNFA/PCRE2 (disabled by default until configured in the UI — keep rulesets right-sized for a dual-core 800 MHz CPU).
  4. **Hardware revisions:** Newer PA-200 revisions (`CN6220` / `U-Boot 8.x`) are not yet verified; always test on a spare SSD first.
  5. **I2C-0 `0x61` warning:** Never probe I2C bus 0 address `0x61` (`i2cget`/`i2cdump`) — it can wedge the I2C bus until a physical power cycle.
  6. **Expected boot messages:** `** Bad partition - ide 2:6 **` during U-Boot is expected (triggers safe fallback to `ide 2:1`). `jc42` `ALARM` at `high = +0.0°C` is normal because U-Boot leaves JC42 threshold registers uninitialized (`46°C` is completely healthy).

---

## Repository Structure

```text
.
├── LICENSE                          # MIT License
├── Makefile                         # Build, build-all, installer, prepare-usb, flash & clean targets
├── build.conf                       # Pinned versions (v0.3.1, OpenWrt v25.12.5, NethSecurity 8.8.1)
├── README.md                        # Project overview (this file)
├── pa200/                           # PA-200 OpenWrt 25.12.5 / Linux 6.12 hardware port (DTS, patches 410/411/412, fan/LEDs)
├── nethsec-pa200/
│   ├── config/                      # Target, MIPS64 compatibility overrides & FRR/Wi-Fi/USB/LXC extras
│   └── files/                       # Banner, 99-pa200-nethsec-init, pa200-cli, USB provisioner & hwmon Telegraf plugin
├── installer/
│   ├── config/                      # Minimal OpenWrt 25.12.5 RAM installer (initramfs) config
│   └── files/                       # In-RAM pa200-install wizard (TFTP + USB/HTTP, PAN-OS backup & SSD flasher)
├── scripts/
│   ├── build_nethsec_pa200.sh       # Reproducible native build & release packaging script (--with-installer)
│   ├── build_installer_initramfs.sh # Compact TFTP+USB RAM installer ELF builder
│   ├── flash_pa200_ssd.sh           # Safe 2-partition MBR SATA SSD flasher (--ram & --root hybrid USB support)
│   └── prepare_pa200_usb.sh         # Prepare USB sticks for upgrade, TFTP installer, or hybrid USB RootFS
├── docs/
│   ├── en/GUIDE.md                  # Full step-by-step tutorial (English)
│   ├── pt/GUIA.md                   # Full step-by-step tutorial (Portuguese)
│   ├── es/GUIA.md                   # Full step-by-step tutorial (Spanish)
│   ├── TECHNICAL_DETAILS.md         # Engineering deep dive (OpenWrt + NethSecurity MIPS64 port)
│   ├── HARDWARE_FINDINGS.md         # Motherboard teardown, IC BOM, bus/register maps & live telemetry
│   └── NOTES_FOR_OTHER_PORTS.md     # Lessons for porting OpenWrt & NethSecurity to other Octeon/non-x86 boxes
├── pictures/                        # High-resolution PA-200 motherboard & IC photos
└── logs/                            # Real PA-200 live verification logs (v0.2.0 & v0.1.0 serial/SSH)
```

---

## License

This project is released under the [MIT License](LICENSE). OpenWrt, Linux Kernel, NethSecurity, FRRouting, Snort 3, and Netifyd remain under their respective upstream open-source licenses.

*Disclaimer: Palo Alto Networks and PA-200 are trademarks of Palo Alto Networks, Inc. NethSecurity is a project by Nethesis S.r.l. This is an independent community hardware preservation port with no official affiliation.*
