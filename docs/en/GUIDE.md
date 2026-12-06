# Step-by-Step User Guide (English)

> **Languages:** **English** | [Português](../pt/GUIA.md) | [Español](../es/GUIA.md) | [Back to README](../../README.md)

This guide walks you through every step of turning a **Palo Alto Networks PA-200** into a **NethSecurity 8.8.1 (OpenWrt 25.12.5 / Linux 6.12)** enterprise firewall and **FRR ("VyOS-like")** router — from opening the metal chassis to accessing the Web UI, configuring BGP/OSPF via `vtysh`, and reverting safely to stock PAN-OS if needed.

---

## Before You Start

### What You Need
* A **Palo Alto Networks PA-200** appliance (verified on `MERLIN` rev `1.0`, `CN6320-AAP` pass `2.2`, `U-Boot 4.1.6.0-7`).
* A **spare 2.5" SATA SSD** (16 GB or larger — strongly recommended so your original PAN-OS SSD remains untouched as an instant backup).
* A **Linux PC** (native Linux or VM with USB pass-through) and a **SATA-to-USB adapter** (or free internal SATA port).
* A **Phillips screwdriver** (to open the chassis and remove the SSD bracket).
* *(Recommended)* An **RJ-45 Cisco-style serial console cable + USB-to-Serial adapter** to monitor boot progress (`9600 8-N-1`, no flow control).
* *(Optional)* A second compatible **4 GB ECC DDR3 UDIMM** module (the PA-200 has **2 full-size DDR3 DIMM slots** and runs seamlessly with **8 GB RAM**).

### Safety Notes
* **Zero U-Boot flash risk:** This method **never** modifies the PA-200's internal 8 MiB U-Boot NOR flash.
* **Verify `/dev/sdX` carefully:** Flashing the wrong disk on your PC will permanently erase it. Always confirm with `lsblk`.
* **Power off and unplug** the PA-200 completely before opening the chassis or handling internal components.

---

## Step 1 — Open the PA-200 Chassis

1. Unplug the power adapter and all Ethernet/console cables from the PA-200.
2. Remove the screws holding the metal top cover (sides and rear) and slide/lift the cover off.
3. Locate the **2.5" SATA SSD** (stock is typically a Virtium StorFly 16 GB drive) mounted on the internal metal bracket, connected via a SATA data cable and a 4-pin power connector.
4. Gently disconnect the SATA data and power cables, then unscrew the SSD from the bracket.
5. *(Optional — 8 GB RAM Upgrade)* Locate the **two blue DDR3 DIMM slots** (`J9` / `J10`) beside the main heatsink ([photo](../../pictures/20261203_160836.jpg)). Installing a second matching 4 GB ECC DDR3 module upgrades the unit to **8 GB RAM** — automatically detected by U-Boot and our kernel (`mem=0`).
6. *(Optional — Mini-PCIe Wi-Fi / 2nd Fan)* The motherboard also exposes a functional 52-pin **Mini-PCIe slot** (`358 RB` / `J5-1`, PCIe Port 0) next to the SATA port and a **2nd 3-pin fan header** (`FAN1` / `Q23`) next to `J10`. Both are supported out of the box.

---

## Step 2 — Back Up the Original PAN-OS SSD (Recommended)

Even when using a spare SSD, making a full compressed backup of your stock Virtium SSD is great practice:

1. Connect the **original** SSD to your Linux PC via SATA-USB.
2. Identify its device letter (replace `/dev/sdX` accordingly):
   ```bash
   lsblk -o NAME,SIZE,MODEL,LABEL
   ```
3. Create a compressed full image:
   ```bash
   sudo dd if=/dev/sdX bs=4M status=progress | gzip -1 > ~/pa200_original_panos.img.gz
   ```
4. Safely disconnect and store the original SSD.

---

## Step 3 — Obtain or Build the NethSecurity PA-200 Images

Clone this repository on your Linux PC:
```bash
git clone https://github.com/ph7ti/port_nethsecurity_to_pa200.git
cd port_nethsecurity_to_pa200
```

### Option A — Download Prebuilt Release Binaries (Recommended)
1. Open the [GitHub Releases](https://github.com/ph7ti/port_nethsecurity_to_pa200/releases) page (`v0.3.0`).
2. Download into `./release/`:
   * `nethsecurity-8.8.1-octeon-generic-paloalto_pa200-vmlinux.elf`
   * `nethsecurity-8.8.1-octeon-generic-paloalto_pa200-rootfs.tar.gz`
   * `SHA256SUMS`
3. Verify integrity:
   ```bash
   (cd release && sha256sum -c --ignore-missing SHA256SUMS)
   ```

### Option B — Build & Customize from Source
Ensure at least **15–20 GB of free space** on a Linux `ext4` filesystem (do **not** build on NTFS/FAT):
```bash
# Install prerequisites (Debian / Ubuntu)
sudo apt update && sudo apt install -y \
  build-essential flex bison g++ gawk gettext git libncurses-dev \
  libssl-dev python3-setuptools rsync swig unzip zlib1g-dev file \
  wget curl zstd xz-utils

# Build full NethSecurity 8.8.1 + FRR + Snort3 + Qosify + Netifyd PA-200 image
make build

# Optional: customize packages before compiling
make menuconfig
make build
```
Compiled images and `SHA256SUMS` are packaged automatically into `./release/`.

---

## Step 4 — Flash the Target SATA SSD

1. Connect your **spare target SATA SSD** to your Linux PC.
2. Identify the whole-disk block device (e.g., `/dev/sdb`, **not** `/dev/sdb1`):
   ```bash
   lsblk -o NAME,SIZE,FSTYPE,LABEL,MODEL,MOUNTPOINTS
   ```
3. Run the flashing script:
   ```bash
   sudo ./scripts/flash_pa200_ssd.sh /dev/sdb
   ```
4. Select the RAM option when prompted:
   * Press **`Enter`** (or `1`) for **Auto-detect (`mem=0`)** *(default — uses all 4 GB or 8 GB reported by U-Boot)*.
   * Or choose `2` (**4 GB**) / `3` (**8 GB**) — or pass `--ram auto`, `--ram 4`, or `--ram 8` directly on the CLI.
   * The script patches the embedded `CMDLINE:` directly inside `/boot/vmlinux.oct2-mp` on the SSD.
5. Verify the target disk summary and type **`YES-PA200`** to proceed.

**Partition layout created on the SSD:**
* **Partition 1 (`/dev/sdX1`, `128 MiB`, classic `ext3` without extents/64bit/metadata_csum):** Holds `/boot/vmlinux.oct2-mp` loaded automatically by U-Boot 2012 (`ide 2:1`).
* **Partition 2 (`/dev/sdX2`, remaining space, `ext4`):** Full writable NethSecurity root filesystem (`/`, ~14.4 GiB on a 16 GB SSD).

6. Once the script prints `SUCCESS!`, safely disconnect the SSD.

---

## Step 5 — Reassemble and Power On the PA-200

1. Mount the flashed SSD onto the PA-200 bracket and reconnect the SATA data and power cables.
2. Close the metal cover and reinstall the screws.
3. *(Recommended for first boot)* Connect a serial console cable to the front **Console** RJ-45 port and open a terminal at **`9600` baud, `8-N-1`, no flow control**:
   ```bash
   picocom -b 9600 /dev/ttyUSB0
   # or: minicom -D /dev/ttyUSB0 -b 9600
   ```
4. Plug in the power adapter.
5. Observe the boot sequence:
   * U-Boot prints `** Bad partition - ide 2:6 **` — **this is normal and expected**, triggering automatic fallback to `ide 2:1 /boot/vmlinux.oct2-mp` after the 5-second countdown.
   * The front **`STATUS`** LED glows amber during kernel boot and turns **solid green** once NethSecurity userspace is ready.
   * After ~60–85 seconds, the login prompt (`NethSec login:`) appears.

---

## Step 6 — Access NethSecurity Web UI, SSH & VyOS-like CLI

### Default Front-Panel Port Mapping

| Physical Port | Linux Interface | PHY / Speed | Default Zone / Role |
| :--- | :--- | :--- | :--- |
| **MGMT** (single RJ-45 next to USB) | `mgmt0` | Broadcom BCM5241 (10/100) | **LAN** (`br-lan`, `192.168.1.1/24`) |
| **Port 1** (leftmost of 4-port block) | `lan0` | Marvell 88E1240 (10/100/1000) | **WAN** (DHCP client) |
| **Port 2** | `lan1` | Marvell 88E1240 (10/100/1000) | **LAN** (`br-lan`, `192.168.1.1/24`) |
| **Port 3** | `lan2` | Marvell 88E1240 (10/100/1000) | **LAN** (`br-lan`, `192.168.1.1/24`) |
| **Port 4** | `lan3` | Marvell 88E1240 (10/100/1000) | **LAN** (`br-lan`, `192.168.1.1/24`) |

### 1. NethSecurity Web UI
1. Connect your PC to **`MGMT`**, **`lan1`**, **`lan2`**, or **`lan3`** (your PC receives an IP in `192.168.1.0/24` via DHCP).
2. Connect your upstream ISP/network to **`lan0`** (WAN).
3. Open **`https://192.168.1.1`** (or **`https://192.168.1.1:9090`**) in your browser and accept the self-signed HTTPS certificate.
4. Sign in with the NethSecurity default credentials:
   * **Username:** `root`
   * **Password:** `Nethesis,1234` *(change immediately via the first-login prompt)*

### 2. SSH, Operational CLI (`pa200-cli`) & FRR Dynamic Routing (`vtysh`)
```bash
ssh root@192.168.1.1
```
Run the built-in operational commands:
```sh
pa200-cli show system        # Model, NethSecurity version, dual-core CPUs, RAM & disk
pa200-cli show hardware      # W83792G/JC42 temperatures, fan RPM, 11 CPLD LEDs, PCIe/USB
pa200-cli show interfaces    # Link speed, state & factory MACs on mgmt0/lan0..lan3
pa200-cli show services      # NethSecurity, FRR, Qosify, Snort3, Netifyd, Fan daemon status
pa200-cli show ip route      # Kernel + FRR routing summary
```
Launch **FRRouting (`vtysh`)** for Cisco/VyOS-style BGP, OSPF, RIP, and BFD configuration:
```sh
# Enable desired routing daemons in /etc/frr/daemons (zebra and staticd are enabled by default)
sed -i 's/^bgpd=no/bgpd=yes/; s/^ospfd=no/ospfd=yes/' /etc/frr/daemons
/etc/init.d/frr restart

# Enter interactive FRR shell
vtysh
```

### 3. Optional: Enable LuCI Web Interface
LuCI is preinstalled alongside NethSecurity UI and can be enabled anytime:
```sh
uci set ns-ui.config.luci_enable=1
uci commit ns-ui
/etc/init.d/ns-ui restart
```

### 4. Dual-Fan Thermal Control (`pa200-fancontrol`)
```sh
uci set pa200_fan.main.mode='auto'          # Primary FAN2: auto | quiet | full
uci set pa200_fan.main.fan1_mode='always'   # Auxiliary FAN1 (DC mode, default: always): always | auto | off
uci set pa200_fan.main.fan1_on_temp='55'    # Activation temperature (°C) when fan1_mode='auto'
uci commit pa200_fan
/etc/init.d/pa200-fancontrol restart
```

---

## Step 7 — USB Upgrades, Hybrid USB RootFS & No-Chassis-Open TFTP Install (`v0.3.0`)

### A. Plug-and-Provision USB Auto-Upgrade (PA-200 already running NethSecurity)
1. Prepare a USB flash drive on your Linux PC:
   ```bash
   sudo ./scripts/prepare_pa200_usb.sh /dev/sdX upgrade
   # Add --clean to reset configuration (sysupgrade -n)
   ```
2. Plug the USB stick into the PA-200 front USB port:
   * `pa200-usb-provision` automatically verifies `SHA256SUMS`, `gzip -t`, and `sysupgrade -T`.
   * The front **`STATUS`** LED blinks amber during verification/flashing, renames `PA200-AUTO-UPGRADE` to `.DONE` (preventing upgrade loops), logs the result to `pa200-usb-upgrade.log` on the stick, and reboots into the new release.
   * Manual CLI alternative: `pa200-cli show usb` and `pa200-cli usb-upgrade`.

### B. No-Chassis-Open Installation via U-Boot TFTP + USB (or HTTP)
If you want to install NethSecurity **without opening the PA-200 cover** (requires serial console + TFTP server on your PC + unlocked `U-Boot 4.1.6.0-7` prompt):
1. Prepare a USB stick with the release files (ext4, supports >4 GB PAN-OS backups):
   ```bash
   sudo ./scripts/prepare_pa200_usb.sh /dev/sdX installer
   ```
2. Serve `nethsecurity-8.8.1-octeon-generic-paloalto_pa200-installer-initramfs.elf` from a TFTP server connected to the PA-200 **`MGMT`** port.
3. Interrupt U-Boot on the serial console (`9600 8-N-1`) and boot the RAM installer:
   ```text
   setenv ipaddr 192.168.1.1
   setenv serverip 192.168.1.10
   tftpboot 0x20000000 nethsecurity-8.8.1-octeon-generic-paloalto_pa200-installer-initramfs.elf
   bootoctlinux 0x20000000
   ```
4. Once the RAM installer shell appears, plug in the USB stick and run:
   ```sh
   pa200-install
   # Or install directly over HTTP without a USB stick:
   # pa200-install --source http://192.168.1.10:8000 --ram auto
   ```
   `pa200-install` offers to back up the stock PAN-OS SSD onto your USB stick (`pa200_original_panos.img.gz`) before partitioning `/dev/sda` and installing NethSecurity.

### C. Hybrid USB RootFS (Kernel on SSD `/dev/sda1`, RootFS on Front USB)
```bash
sudo ./scripts/prepare_pa200_usb.sh /dev/sdY rootfs
# Follow the printed PARTUUID command to point the SSD kernel at the USB rootfs:
sudo ./scripts/flash_pa200_ssd.sh /dev/sdX --ram auto --root PARTUUID=<printed-uuid>
```

---

## Reverting to Stock PAN-OS

Because the PA-200's U-Boot NOR flash was **never modified**:
1. Power off and unplug the PA-200.
2. Reinstall your original Virtium PAN-OS SSD (or restore `~/pa200_original_panos.img.gz` onto a 16 GB SSD with `gunzip -c ~/pa200_original_panos.img.gz | sudo dd of=/dev/sdX bs=4M status=progress`).
3. Power on — stock PAN-OS boots identically to factory state.
