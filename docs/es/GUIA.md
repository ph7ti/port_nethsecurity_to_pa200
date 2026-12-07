# Guía Paso a Paso de Uso (Español)

> **Idiomas:** [English](../en/GUIDE.md) | [Português](../pt/GUIA.md) | **Español** | [Volver al README](../../README.md)

Esta guía explica paso a paso cómo convertir un **Palo Alto Networks PA-200** en un firewall enterprise **NethSecurity 8.8.1 (OpenWrt 25.12.5 / Linux 6.12)** con enrutamiento dinámico **FRR ("VyOS-like")** — desde abrir el chasis metálico hasta acceder a la interfaz web, configurar BGP/OSPF mediante `vtysh` y revertir de forma segura al PAN-OS original.

---

## Antes de Empezar

### Qué Necesitas
* Un firewall **Palo Alto Networks PA-200** (probado en placa `MERLIN` rev `1.0`, `CN6320-AAP` pass `2.2`, `U-Boot 4.1.6.0-7`).
* Un **SSD SATA 2.5" de repuesto** (16 GB o superior — muy recomendable para conservar el SSD original de PAN-OS intacto como respaldo instantáneo).
* Un **PC Linux** (nativo o VM con passthrough USB) y un **adaptador SATA-a-USB** (o puerto SATA interno libre).
* Un **destornillador Phillips** (para abrir el chasis y retirar el soporte del SSD).
* *(Recomendado)* Un **cable de consola serial RJ-45 tipo Cisco + adaptador USB-Serial** para ver el arranque (`9600 8-N-1`, sin control de flujo).
* *(Opcional)* Un segundo módulo compatible de **4 GB DDR3 ECC UDIMM** (el PA-200 tiene **2 ranuras DDR3 estándar** y soporta **8 GB de RAM** de forma nativa).

### Notas de Seguridad
* **Cero riesgo en la flash de U-Boot:** Este método **nunca** escribe en la flash NOR interna de 8 MiB del PA-200.
* **Verifica `/dev/sdX` cuidadosamente:** Grabar en el disco equivocado de tu PC borrará sus datos permanentemente. Comprueba siempre con `lsblk`.
* **Apaga y desconecta la alimentación** del PA-200 antes de abrir el chasis o manipular SSD/RAM.

---

## Paso 1 — Abrir el Chasis del PA-200

1. Desconecta el adaptador de corriente y todos los cables Ethernet y de consola del PA-200.
2. Retira los tornillos que sujetan la tapa metálica superior (laterales y parte trasera) y desliza/levanta la cubierta.
3. Localiza el **SSD SATA 2.5"** (de fábrica suele ser un Virtium StorFly de 16 GB) montado en su soporte metálico interno, conectado mediante un cable de datos SATA y un conector de alimentación de 4 pines.
4. Desconecta con cuidado los cables SATA y de alimentación y desatornilla el SSD del soporte.
5. *(Opcional — Ampliación a 8 GB de RAM)* Localiza las **dos ranuras azules DDR3 DIMM** (`J9` / `J10`) junto al disipador principal ([foto](../../pictures/20261203_160836.jpg)). Instalar un segundo módulo compatible de 4 GB DDR3 ECC eleva el equipo a **8 GB de RAM**, detectados automáticamente por U-Boot y nuestro kernel (`mem=0`).
6. *(Opcional — Wi-Fi Mini-PCIe / 2º Ventilador)* La placa también cuenta con una ranura **Mini-PCIe de 52 pines** funcional (`358 RB` / `J5-1`, PCIe Port 0) junto al conector SATA y un **2º conector de ventilador de 3 pines** (`FAN1` / `Q23`) junto a `J10`, ambos soportados de serie.

---

## Paso 2 — Hacer Respaldo del SSD Original de PAN-OS (Recomendado)

Incluso usando un SSD de repuesto, guardar una imagen comprimida del SSD Virtium original es una excelente práctica:

1. Conecta el SSD **original** a tu PC Linux mediante SATA-USB.
2. Identifica su letra de dispositivo (reemplaza `/dev/sdX` según corresponda):
   ```bash
   lsblk -o NAME,SIZE,MODEL,LABEL
   ```
3. Crea una imagen completa comprimida:
   ```bash
   sudo dd if=/dev/sdX bs=4M status=progress | gzip -1 > ~/pa200_original_panos.img.gz
   ```
4. Desconecta de forma segura el SSD original y guárdalo en un lugar seguro.

---

## Paso 3 — Obtener o Compilar las Imágenes de NethSecurity PA-200

Clona este repositorio en tu PC Linux:
```bash
git clone https://github.com/ph7ti/port_nethsecurity_to_pa200.git
cd port_nethsecurity_to_pa200
```

### Opción A — Descargar Binarios Precompilados (Recomendado)
1. Abre la página de [GitHub Releases](https://github.com/ph7ti/port_nethsecurity_to_pa200/releases) (`v0.3.1`).
2. Descarga en `./release/`:
   * `nethsecurity-8.8.1-octeon-generic-paloalto_pa200-vmlinux.elf`
   * `nethsecurity-8.8.1-octeon-generic-paloalto_pa200-rootfs.tar.gz`
   * `SHA256SUMS`
3. Verifica la integridad:
   ```bash
   (cd release && sha256sum -c --ignore-missing SHA256SUMS)
   ```

### Opción B — Compilar y Personalizar desde el Código Fuente
Asegúrate de contar con al menos **15–20 GB libres** en un sistema de archivos Linux `ext4` (**no** compiles sobre NTFS/FAT):
```bash
# Instalar dependencias (Debian / Ubuntu)
sudo apt update && sudo apt install -y \
  build-essential flex bison g++ gawk gettext git libncurses-dev \
  libssl-dev python3-setuptools rsync swig unzip zlib1g-dev file \
  wget curl zstd xz-utils

# Compilar imagen completa (NethSecurity 8.8.1 + FRR + Snort3 + Qosify + Netifyd)
make build

# Opcional: personalizar paquetes antes de compilar
make menuconfig
make build
```
Las imágenes compiladas y `SHA256SUMS` se guardarán automáticamente en `./release/`.

---

## Paso 4 — Grabar el SSD SATA de Destino

1. Conecta tu **SSD SATA de repuesto** a tu PC Linux.
2. Verifica el nombre del disco completo (ej.: `/dev/sdb`, **no** `/dev/sdb1`):
   ```bash
   lsblk -o NAME,SIZE,FSTYPE,LABEL,MODEL,MOUNTPOINTS
   ```
3. Ejecuta el script de grabación:
   ```bash
   sudo ./scripts/flash_pa200_ssd.sh /dev/sdb
   ```
4. Cuando pregunte por la memoria RAM:
   * Pulsa **`Enter`** (o `1`) para **Auto-detect (`mem=0`)** *(predeterminado — usa toda la RAM de 4 GB u 8 GB detectada por U-Boot)*.
   * O elige `2` (**4 GB**) / `3` (**8 GB**) — o pasa directamente `--ram auto`, `--ram 4` o `--ram 8`.
   * El script parchea la `CMDLINE:` embebida dentro de `/boot/vmlinux.oct2-mp` en el SSD.
5. Revisa el resumen del dispositivo y escribe **`YES-PA200`** para continuar.

**Particiones creadas en el SSD:**
* **Partición 1 (`/dev/sdX1`, `128 MiB`, `ext3` clásico sin extents/64bit/metadata_csum):** Contiene `/boot/vmlinux.oct2-mp`, cargado automáticamente por U-Boot 2012 (`ide 2:1`).
* **Partición 2 (`/dev/sdX2`, espacio restante, `ext4`):** Sistema de archivos raíz escribible completo de NethSecurity (`/`, ~14,4 GiB en SSD de 16 GB).

6. Cuando aparezca `SUCCESS!`, desconecta el SSD de forma segura.

---

## Paso 5 — Reensamblar y Encender el PA-200

1. Monta el SSD grabado en el soporte interno del PA-200 y reconecta los cables SATA de datos y alimentación.
2. Cierra la tapa metálica y vuelve a colocar los tornillos.
3. *(Recomendado para el primer arranque)* Conecta el cable de consola al puerto RJ-45 **Console** frontal y abre tu terminal a **`9600` baudios, `8-N-1`, sin control de flujo**:
   ```bash
   picocom -b 9600 /dev/ttyUSB0
   # o: minicom -D /dev/ttyUSB0 -b 9600
   ```
4. Conecta el cable de alimentación.
5. Observa el arranque:
   * U-Boot mostrará `** Bad partition - ide 2:6 **` — **es completamente normal y esperado**, activando el respaldo automático hacia `ide 2:1 /boot/vmlinux.oct2-mp` tras la cuenta regresiva de 5 segundos.
   * El LED frontal **`STATUS`** brilla en ámbar durante el inicio y cambia a **verde fijo** cuando NethSecurity está listo.
   * Tras ~60–85 segundos aparecerá `NethSec login:`.

---

## Paso 6 — Acceder a la Web UI de NethSecurity, SSH y CLI Estilo VyOS

### Mapeo Predeterminado de Puertos Frontales

| Puerto Físico | Interfaz Linux | PHY / Velocidad | Zona / Rol Predeterminado |
| :--- | :--- | :--- | :--- |
| **MGMT** (RJ-45 individual junto al USB) | `mgmt0` | Broadcom BCM5241 (10/100) | **LAN** (`br-lan`, `192.168.1.1/24`) |
| **Puerto 1** (extremo izquierdo del bloque de 4) | `lan0` | Marvell 88E1240 (10/100/1000) | **WAN** (cliente DHCP) |
| **Puerto 2** | `lan1` | Marvell 88E1240 (10/100/1000) | **LAN** (`br-lan`, `192.168.1.1/24`) |
| **Puerto 3** | `lan2` | Marvell 88E1240 (10/100/1000) | **LAN** (`br-lan`, `192.168.1.1/24`) |
| **Puerto 4** | `lan3` | Marvell 88E1240 (10/100/1000) | **LAN** (`br-lan`, `192.168.1.1/24`) |

### 1. Interfaz Web de NethSecurity
1. Conecta tu equipo a **`MGMT`**, **`lan1`**, **`lan2`** o **`lan3`** (recibirás una IP por DHCP en `192.168.1.0/24`).
2. Conecta tu enlace de internet en **`lan0`** (WAN).
3. Abre **`https://192.168.1.1`** (o **`https://192.168.1.1:9090`**) en tu navegador y acepta el certificado autofirmado.
4. Inicia sesión con las credenciales predeterminadas de NethSecurity:
   * **Usuario:** `root`
   * **Contraseña:** `Nethesis,1234` *(cámbiala de inmediato en el primer inicio de sesión)*

### 2. SSH, CLI Operacional (`pa200-cli`) y Enrutamiento Dinámico FRR (`vtysh`)
```bash
ssh root@192.168.1.1
```
Comandos operacionales incluidos:
```sh
pa200-cli show system        # Modelo, versión NethSecurity, CPUs dual-core, RAM y disco
pa200-cli show hardware      # Temperaturas W83792G/JC42, RPM ventiladores, 11 LEDs CPLD, PCIe/USB
pa200-cli show interfaces    # Velocidad, enlace y MACs de fábrica en mgmt0/lan0..lan3
pa200-cli show services      # Estado de NethSecurity, FRR, Qosify, Snort3, Netifyd y Fan
pa200-cli show ip route      # Tabla de rutas del kernel + resumen FRR
```
Para configurar **BGP, OSPF, RIP y BFD** al estilo VyOS/Cisco con **FRRouting (`vtysh`)**:
```sh
# Habilita los demonios deseados en /etc/frr/daemons (zebra y staticd ya vienen activos)
sed -i 's/^bgpd=no/bgpd=yes/; s/^ospfd=no/ospfd=yes/' /etc/frr/daemons
/etc/init.d/frr restart

# Abre la consola interactiva de FRR
vtysh
```

### 3. Opcional: Habilitar la Interfaz Web LuCI
LuCI viene preinstalado junto a NethSecurity UI y se puede activar en cualquier momento:
```sh
uci set ns-ui.config.luci_enable=1
uci commit ns-ui
/etc/init.d/ns-ui restart
```

### 4. Control Térmico Dual-Fan (`pa200-fancontrol`)
```sh
uci set pa200_fan.main.mode='auto'          # Ventilador principal FAN2: auto | quiet | full
uci set pa200_fan.main.fan1_mode='always'   # Ventilador auxiliar FAN1 (modo DC, predeterminado: always): always | auto | off
uci set pa200_fan.main.fan1_on_temp='55'    # Umbral de temperatura (°C) cuando fan1_mode='auto'
uci commit pa200_fan
/etc/init.d/pa200-fancontrol restart
```

---

## Paso 7 — Actualización por USB, RootFS Híbrido USB e Instalación sin Abrir el Chasis (`v0.3.0`)

### A. Actualización Automática por USB (*Plug-and-Provision*)
Para actualizar un PA-200 que ya ejecuta nuestro NethSecurity sin abrir el chasis ni usar SSH:
1. Prepara una memoria USB en tu PC Linux:
   ```bash
   sudo ./scripts/prepare_pa200_usb.sh /dev/sdX upgrade
   # Añade --clean para restablecer la configuración (sysupgrade -n)
   ```
2. Conecta el USB al puerto frontal del PA-200:
   * `pa200-usb-provision` verifica automáticamente `SHA256SUMS`, `gzip -t` y `sysupgrade -T`.
   * El LED **`STATUS`** parpadea en ámbar durante el proceso, renombra `PA200-AUTO-UPGRADE` a `.DONE` (evitando bucles), guarda el registro en `pa200-usb-upgrade.log` y reinicia en la nueva versión.
   * Alternativa manual por SSH: `pa200-cli show usb` y `pa200-cli usb-upgrade`.

### B. Instalación sin Abrir el Chasis vía U-Boot TFTP + USB (o HTTP)
Requiere cable de consola serial + servidor TFTP en tu PC + acceso al prompt de `U-Boot 4.1.6.0-7`:
1. Prepara una memoria USB (en `ext4`, compatible con respaldos >4 GB de PAN-OS):
   ```bash
   sudo ./scripts/prepare_pa200_usb.sh /dev/sdX installer
   ```
2. Sirve `nethsecurity-8.8.1-octeon-generic-paloalto_pa200-installer-initramfs.elf` por TFTP conectado al puerto **`MGMT`** del PA-200.
3. En el prompt de U-Boot (`9600 8-N-1`), carga el instalador en RAM:
   ```text
   setenv ipaddr 192.168.1.1
   setenv serverip 192.168.1.10
   tftpboot 0x20000000 nethsecurity-8.8.1-octeon-generic-paloalto_pa200-installer-initramfs.elf
   bootoctlinux 0x20000000
   ```
4. En el instalador en RAM, conecta el USB y ejecuta:
   ```sh
   pa200-install
   # O instala directamente por HTTP sin memoria USB:
   # pa200-install --source http://192.168.1.10:8000 --ram auto
   ```
   `pa200-install` ofrece respaldar el SSD original de PAN-OS en el USB (`pa200_original_panos.img.gz`) antes de particionar `/dev/sda` e instalar NethSecurity.

### C. Arranque Híbrido (Kernel en SSD `/dev/sda1`, RootFS en USB)
```bash
sudo ./scripts/prepare_pa200_usb.sh /dev/sdY rootfs
sudo ./scripts/flash_pa200_ssd.sh /dev/sdX --ram auto --root PARTUUID=<uuid-mostrado>
```

---

## Revertir al PAN-OS Original

Como la flash NOR de U-Boot **nunca se modificó**:
1. Apaga y desconecta la alimentación del PA-200.
2. Reinstala el SSD Virtium original de PAN-OS (o restaura `~/pa200_original_panos.img.gz` en un SSD de 16 GB con `gunzip -c ~/pa200_original_panos.img.gz | sudo dd of=/dev/sdX bs=4M status=progress`).
3. Enciende el equipo — PAN-OS arrancará exactamente como de fábrica.
