# Palo Alto PA-200 Hardware Findings & Live NethSecurity Telemetry

> [Back to README](../README.md) | [Technical Details](TECHNICAL_DETAILS.md) | [Notes for Other Ports](NOTES_FOR_OTHER_PORTS.md)

Complete hardware documentation compiled from physical motherboard teardown ([pictures/](../pictures/)), U-Boot inspection (`printenv`, `hmd`, `cpld_reg display`, `pci`), stock PAN-OS `dmesg`, OpenWrt 24.10 probing (`lspci`, `mdio`, `i2cdetect`), and live **NethSecurity 8.7.2** execution logs ([logs/bootlog.txt](../logs/bootlog.txt), [logs/ssh_log.txt](../logs/ssh_log.txt)).

---

## 1. System Overview (Tested Unit)

| Property | Value |
| :--- | :--- |
| **Model** | Palo Alto Networks PA-200 |
| **Internal Board Codename** | `MERLIN` rev `1.0` (`CVMX_BOARD_TYPE_MERLIN`) |
| **PCB / ODM Markings** | `B930A403AB3B800821 MADE IN TAIWAN`, sticker `(R)COB-B800-3501 101` / `BIOS:V1.1.0.B0` |
| **SoC / CPU** | Cavium **OCTEON II CN6320-AAP pass 2.2** (Dual-Core MIPS64r2 Big-Endian, CPU rev `000d900a`) |
| **Clocks** | Core `800 MHz`, IO `800 MHz`, DDR `666 MHz` (`1332 MT/s`) |
| **RAM** | **2× full-size ECC DDR3 DIMM slots** (`J9`, `J10`, hardware ECC via `octeon_lmc_edac`). Stock: 1× 4 GB Virtium ECC DDR3 (Micron `D9PFJ`). **Verified live with 2× 4 GB = 8 GB (`8,139 MB` usable in NethSecurity)!** |
| **Bootloader** | `U-Boot 4.1.6.0-7` (Apr 18 2012) stored in 8 MiB parallel CFI NOR Flash |
| **Storage** | 2.5" SATA SSD — stock: `Virtium StorFly VSFA25RC016G-201` (16 GB / 14.84 GiB, LBA48) |
| **Console** | Front RJ-45 (`Amphenol`), RS-232 (`9600 8-N-1`, no flow control), `ttyS0` @ `0x1180000000800` |

---

## 2. Motherboard IC Bill of Materials (BOM)

Refer to high-resolution photos in [pictures/](../pictures/):

| Component | Chip / Marking | Bus / Address | Linux Driver | Photo Reference |
| :--- | :--- | :--- | :--- | :--- |
| **SoC** | Cavium `CN6320-AAP` (under large heatsink) | Native | `octeon` | [Full Board](../pictures/20261203_160722.jpg) |
| **SATA Controller** | **Silicon Image `SiI3132CNU`** (`QCN339.1-1`) | PCIe Port 1 (`02:00.0`, `1095:3132`) | `sata_sil24` (`CONFIG_SATA_SIL24=y`) | [SATA Close-up](../pictures/20261203_160858.jpg) |
| **Quad Data Ethernet PHY** | **Marvell `88E1240`** (under small heatsink + `GST5009 LF` magnetics) | MDIO `smi0` (`0x1180000001800`) @ `0x00`–`0x03`, PHY ID `0x01410e31` | `marvell` (`CONFIG_MARVELL_PHY=y`) | [Front Ports / PHY](../pictures/20261203_160722.jpg) |
| **Mgmt Ethernet PHY** | **Broadcom `BCM5241`** (`U12`, 25 MHz xtal + `Pulse H1102NL`) | MDIO `smi1` (`0x1180000001900`) @ `0x00`, PHY ID `0x0143bc31` | `broadcom` (`CONFIG_BROADCOM_PHY=y`) | [Mgmt PHY & Console](../pictures/20261203_160736.jpg) |
| **CPLD** | **Lattice `LCMXO640C-3TN100C`** (MachXO 640) | Bootbus CS2 `0x1b040000` (8-bit, 64 KiB, version `0x15`) | Built-in PA-200 CPLD LED driver (`/sys/class/leds/pa200:*`) | [CPLD & Hwmon](../pictures/20261203_161019.jpg) |
| **Hardware Monitor** | **Winbond `W83792G`** (`U10`) | I2C `twsi0` (`0-002c`, subclient `0x48`) | `w83792d` (`CONFIG_SENSORS_W83792D=y`) + PA-200 PWM quirk | [CPLD & Hwmon](../pictures/20261203_161019.jpg) |
| **RTC** | **Intersil/Xicor `X1226`** (+ `CR1220` coin cell) | I2C `twsi0` (`0-006f`) | `rtc-x1205` (`CONFIG_RTC_DRV_X1205=y`) | [Battery Area](../pictures/20261203_160736.jpg) |
| **Boot NOR Flash** | 8 MiB CFI parallel NOR (`U34`, TSOP-56, `QC OK` sticker) | Bootbus CS0 `0x1f400000` (1×16 in 8-bit bank) | Intentionally disabled in DTS for anti-brick safety | [Flash & JTAG](../pictures/20261203_161019.jpg) |
| **Clock Generator** | `ICS 413512B1100L` | Clock tree | Hardware configured | [Board Center](../pictures/20261203_160736.jpg) |
| **USB 2.0 Host** | Native CN6320 `uctl` (front USB-A port) | `0x16f0000000000` (EHCI) / `0x400` (OHCI), IRQ `56` | `ehci-platform` / `ohci-platform` | [Front Panel](../pictures/20261203_161001.jpg) |
| **Mini-PCIe Slot** | 52-pin Mini-PCIe (`358 RB` / `J5-1` half-height clip) | PCIe Port 0 (`01:00.0`, Gen1 x1) | `iwlwifi`, `ath9k`, `ath10k`, `mt76x2` | [Mini-PCIe & SATA](../pictures/20261203_160858.jpg) |
| **Dual Fan Power Stages** | 2× ON Semi `MJD45H11` (`Q10` primary, `Q23` aux) + `2N7002` | `W83792G` `FAN2` (PWM) & `FAN1` (DC) | `w83792d` + `pa200-fancontrol` | [2nd Fan Header](../pictures/20261204_152233.png) |
| **Debug Headers** | `J1` (14-pin EJTAG), `JP3` (PLD JTAG), `CASE OPEN`, `PWRBT`, `RESET` | — | — | [JTAG & Edge](../pictures/20261203_160747.jpg) |

---

## 3. Notable Hardware Discoveries

### 1. Upgradable ECC DDR3 RAM (4 GB → 8 GB Verified Live)
The PA-200 provides **two standard full-size ECC DDR3 DIMM sockets** (`J9`, `J10`, [20261203_160836.jpg](../pictures/20261203_160836.jpg)).
* Stock: 1× 4 GB ECC DDR3 (Virtium / Micron `D9PFJ`).
* Adding a second matching 4 GB module is immediately recognized by U-Boot (`DRAM: 8192 MB`) and unlocked automatically by `mem=0` (**`8,139 MB` usable RAM** in NethSecurity, leaving **~7.8 GB free** with the entire NethSecurity + FRR + Qosify + Netdata stack running!).

### 2. Non-AHCI PCIe SATA II Controller (`SiI3132CNU`)
PCIe Port 1 (x1, Gen1) drives a **Silicon Image SiI3132** (`1095:3132`), requiring `sata_sil24` built directly into the kernel (`CONFIG_SATA_SIL24=y`). Standard AHCI kernels will not detect the SSD.

### 3. True 5-Port Direct PHY Architecture (No Proprietary Switch ASIC)
All 5 RJ-45 ports are exposed directly as independent Linux network interfaces (`mgmt0`, `lan0`–`lan3`) via standard **Broadcom BCM5241** (`smi1 @ 0`) and **Marvell 88E1240** (`smi0 @ 0..3`) PHYs, preserving factory MAC addresses with zero switch-chip reverse engineering needed.

### 4. Active Internal Mini-PCIe Expansion Slot (`358 RB` / `J5-1`, PCIe Port 0)
Wired to **CN6320 PCIe Port 0** (`bus 0000:01`, x1, Gen1 2.5 GT/s — PCIe lanes, not mSATA). Verified live in NethSecurity (`logs/ssh_log.txt`):
```text
01:00.0 Network controller: Intel Corporation Centrino Advanced-N 6205 [Taylor Peak] (rev 34)
02:00.0 Mass storage controller: Silicon Image, Inc. SiI 3132 Serial ATA Raid II Controller (rev 01)
```
*(Intel Centrino 6205 supports 2.4 GHz AP and 2.4/5 GHz client; Atheros `ath9k`/`ath10k` and MediaTek `mt76x2` cards are also pre-enabled for full dual-band 5 GHz AP mode.)*

### 5. Software-Unlocked 2nd Fan Header (`FAN1` / `Q23`)
Next to DDR3 slot `J10` ([20261204_152233.png](../pictures/20261204_152233.png)), the board populates a complete second 3-pin fan power stage (`MJD45H11` `Q23` + `2N7002` `Q22` + tach pull-up `R455`) wired to `W83792G` **`FAN1` / `PWM1` (reg `0x81`)**. Unlike `FAN2` (PWM mode), `FAN1` requires **DC mode (`pwm1_mode = 0`)** to spin (~4,100–4,300 RPM), which `pa200-fancontrol` handles automatically (`fan1_mode`: `auto`, `always`, or `off`).

---

## 4. Verified Live NethSecurity 8.7.2 Telemetry (`logs/ssh_log.txt`)

```text
Model       : Palo Alto Networks PA-200
Distribution: NethSecurity 8.7.2-pa200 v24.10.5
Kernel      : Linux 6.6.119 mips64
CPUs Online : 0-1
Mem         : 8139056 KiB total | 216144 KiB used | 7827532 KiB available
RootFS      : /dev/root 14.4G total | 260.9M used (2%) | 13.4G available

w83792d-i2c-0-2c:
  in0: 1.01 V | in4: 3.30 V | in5: 2.51 V | in6: 4.97 V | in7: 4.92 V
  fan2: 2678 RPM (quiet idle) | temp1 (CPU): +51.0°C
jc42-i2c-0-18 / 0-19 (DDR3 DIMM 0 & 1): +46.2°C / +46.5°C

CPLD LEDs active at ready state:
  pa200:green:power=1, pa200:green:status=1, pa200:green:fan=1, pa200:green:temp=1
```

---

## 5. Reference Bus, CPLD & Storage Maps

### MDIO Bus Scan
```text
=== MDIO 8001180000001800 (smi0) ===
0x00..0x03  0x01410e31  Marvell 88E1240 (lan0..lan3)

=== MDIO 8001180000001900 (smi1) ===
0x00        0x0143bc31  Broadcom BCM5241 (mgmt0)
```

### I2C Bus 0 (`twsi0`, `0x1180000001000`)
* `0x18`, `0x19`: DDR3 DIMM 0 & DIMM 1 JEDEC JC42.4 thermal sensors (`jc42`)
* `0x2c` (+ subclient `0x48`): Winbond `W83792G` hardware monitor & dual-fan controller (`w83792d`)
* `0x30`, `0x31`: DDR3 DIMM SPD write-protect
* `0x50`, `0x51`: DDR3 DIMM SPD EEPROMs
* `0x54`, `0x57`: Board / TLV EEPROMs
* `0x61`: **WARNING — DO NOT PROBE** (wedges I2C-0 SDA low until physical power cycle)
* `0x6f`: Xicor/Intersil `X1226` RTC (`rtc-x1205`)

### CPLD Registers (Bootbus CS2 @ `0x1b040000`, 8-bit)
```text
Offset 0  MERLIN_CPLD_REG_VERSION          = 0x15  (RO)
Offset 1  MERLIN_CPLD_REG_PWD_GOOD_STATUS  = 0xff  (RO)
Offset 2  MERLIN_CPLD_REG_RESET_CTRL       = 0xff  (DO NOT WRITE — resets board!)
Offset 3  MERLIN_CPLD_REG_LED_CTRL0        = 0x01  (RW, 7 bits: 0x7f)
Offset 4  MERLIN_CPLD_REG_LED_CTRL1        = 0x00  (RW, 4 bits: 0x0f)
Offset 5  MERLIN_CPLD_REG_GPIO_CAV         = 0x00
Offset 6  MERLIN_CPLD_REG_PW_SHUTDOWN      = 0x03  (DO NOT WRITE — powers off board!)
Offset 7  MERLIN_CPLD_REG_FAIL_SAFE_NOTIF  = 0x01
Offset 8  MERLIN_CPLD_REG_FAIL_SAFE_CTRL   = 0x00
```

| Register | Bit | Mask | Front-Panel LED | Color | Linux `/sys/class/leds/` Device |
| :--- | :---: | :---: | :--- | :--- | :--- |
| `LED_CTRL0` (3) | 0 | `0x01` | `PWR` | Green | `pa200:green:power` |
| `LED_CTRL0` (3) | 1 | `0x02` | `FAN` | Green | `pa200:green:fan` |
| `LED_CTRL0` (3) | 2 | `0x04` | `FAN` | Red | `pa200:red:fan` |
| `LED_CTRL0` (3) | 3 | `0x08` | `ALARM` | Green | `pa200:green:alarm` |
| `LED_CTRL0` (3) | 4 | `0x10` | `ALARM` | Red | `pa200:red:alarm` |
| `LED_CTRL0` (3) | 5 | `0x20` | `STATUS` | Green | `pa200:green:status` |
| `LED_CTRL0` (3) | 6 | `0x40` | `STATUS` | Amber | `pa200:amber:status` |
| `LED_CTRL1` (4) | 0 | `0x01` | `HA` | Green | `pa200:green:ha` |
| `LED_CTRL1` (4) | 1 | `0x02` | `HA` | Amber | `pa200:amber:ha` |
| `LED_CTRL1` (4) | 2 | `0x04` | `TEMP` | Green | `pa200:green:temp` |
| `LED_CTRL1` (4) | 3 | `0x08` | `TEMP` | Amber | `pa200:amber:temp` |

### Stock 8 MiB CFI NOR Flash MTD Layout (Reference Only — DO NOT OVERWRITE)
```text
0x000000-0x100000 : "ub"          (1 MiB    - Primary U-Boot)
0x100000-0x3d0000 : "maint"       (2880 KiB - Maintenance recovery)
0x3d0000-0x3e0000 : "sysroot0"    (64 KiB   - Sysroot0 metadata)
0x3e0000-0x3f0000 : "sysroot1"    (64 KiB   - Sysroot1 metadata)
0x3f0000-0x400000 : "U-boot-env"  (64 KiB   - U-Boot environment)
0x400000-0x500000 : "ub-fs"       (1 MiB    - Failsafe U-Boot)
```
