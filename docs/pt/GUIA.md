# Guia Passo a Passo de Uso (Português)

> **Idiomas:** [English](../en/GUIDE.md) | **Português** | [Español](../es/GUIA.md) | [Voltar ao README](../../README.md)

Este guia mostra todas as etapas para transformar um **Palo Alto Networks PA-200** em um firewall enterprise **NethSecurity 8.8.1 (OpenWrt 25.12.5 / Linux 6.12)** com roteamento dinâmico **FRR ("VyOS-like")** — desde a abertura do chassi metálico até o acesso à interface Web, uso do `vtysh`/`pa200-cli` e retorno seguro ao PAN-OS original.

---

## Antes de Começar

### O que Você Vai Precisar
* Um firewall **Palo Alto Networks PA-200** (testado em placa `MERLIN` rev `1.0`, `CN6320-AAP` pass `2.2`, `U-Boot 4.1.6.0-7`).
* Um **SSD SATA 2.5" reserva** (16 GB ou maior — altamente recomendado para manter seu SSD original do PAN-OS intacto como backup imediato).
* Um **PC Linux** (nativo ou VM com passthrough USB) e um **adaptador SATA-para-USB** (ou porta SATA interna livre).
* Uma **chave Phillips** (para abrir o chassi e remover o suporte do SSD).
* *(Recomendado)* Um **cabo console serial RJ-45 padrão Cisco + adaptador USB-Serial** para acompanhar o boot (`9600 8-N-1`, sem controle de fluxo).
* *(Opcional)* Um segundo pente compatível de **4 GB DDR3 ECC UDIMM** (o PA-200 possui **2 slots DDR3 full-size** e funciona nativamente com **8 GB de RAM**).

### Avisos de Segurança
* **Risco zero na flash do U-Boot:** Este procedimento **nunca** grava na flash NOR interna de 8 MiB do PA-200.
* **Confira `/dev/sdX` com atenção:** Gravar no disco errado do PC apagará os dados permanentemente. Sempre confirme antes com `lsblk`.
* **Desligue e desconecte a fonte** do PA-200 antes de abrir a tampa ou manusear SSD/RAM.

---

## Passo 1 — Abrir o Chassi do PA-200

1. Desconecte a fonte de energia e todos os cabos de rede e console do PA-200.
2. Remova os parafusos que fixam a tampa superior metálica (laterais e traseira) e deslize/levante a tampa.
3. Localize o **SSD SATA 2.5"** (de fábrica, geralmente um Virtium StorFly 16 GB) preso ao suporte interno metálico, ligado por um cabo SATA de dados e um cabo de alimentação de 4 pinos.
4. Desconecte com cuidado os cabos de dados e energia do SSD e desparafuse o SSD do suporte.
5. *(Opcional — Upgrade para 8 GB de RAM)* Note os **dois slots azuis de memória DDR3** (`J9` / `J10`) ao lado do dissipador principal ([foto](../../pictures/20261203_160836.jpg)). Se possuir um segundo pente compatível de 4 GB DDR3 ECC, instale-o agora — o U-Boot e nosso kernel (`mem=0`) detectam automaticamente os **8 GB**.
6. *(Opcional — Wi-Fi Mini-PCIe / 2º Cooler)* A placa também possui um slot **Mini-PCIe de 52 pinos** funcional (`358 RB` / `J5-1`, PCIe Port 0) ao lado do conector SATA e um **2º header de ventoinha de 3 pinos** (`FAN1` / `Q23`) ao lado do slot `J10`, ambos suportados de fábrica.

---

## Passo 2 — Fazer Backup do SSD Original do PAN-OS (Recomendado)

Mesmo utilizando um SSD reserva, guardar uma imagem compactada do SSD Virtium original é excelente prática:

1. Conecte o SSD **original** no seu PC Linux via adaptador SATA-USB.
2. Identifique a letra do dispositivo (substitua `/dev/sdX` pela letra correta):
   ```bash
   lsblk -o NAME,SIZE,MODEL,LABEL
   ```
3. Gere o backup completo compactado:
   ```bash
   sudo dd if=/dev/sdX bs=4M status=progress | gzip -1 > ~/pa200_original_panos.img.gz
   ```
4. Desconecte o SSD original com segurança e guarde-o em local seguro.

---

## Passo 3 — Baixar ou Compilar as Imagens do NethSecurity PA-200

Clone este repositório no seu PC Linux:
```bash
git clone https://github.com/ph7ti/port_nethsecurity_to_pa200.git
cd port_nethsecurity_to_pa200
```

### Opção A — Baixar Binários Pré-compilados (Recomendado)
1. Acesse a página de [GitHub Releases](https://github.com/ph7ti/port_nethsecurity_to_pa200/releases) (`v0.3.0`).
2. Baixe os arquivos abaixo para a pasta `./release/`:
   * `nethsecurity-8.8.1-octeon-generic-paloalto_pa200-vmlinux.elf`
   * `nethsecurity-8.8.1-octeon-generic-paloalto_pa200-rootfs.tar.gz`
   * `SHA256SUMS`
3. Valide a integridade:
   ```bash
   (cd release && sha256sum -c --ignore-missing SHA256SUMS)
   ```

### Opção B — Compilar e Customizar a partir do Código-Fonte
Garanta pelo menos **15–20 GB livres** em um sistema de arquivos Linux `ext4` (**não** compile em partição NTFS/FAT):
```bash
# Instalar dependências (Debian / Ubuntu)
sudo apt update && sudo apt install -y \
  build-essential flex bison g++ gawk gettext git libncurses-dev \
  libssl-dev python3-setuptools rsync swig unzip zlib1g-dev file \
  wget curl zstd xz-utils

# Compilar a imagem completa (NethSecurity 8.8.1 + FRR + Snort3 + Qosify + Netifyd)
make build

# Opcional: customizar pacotes antes de compilar
make menuconfig
make build
```
Os binários compilados e o `SHA256SUMS` serão gerados automaticamente em `./release/`.

---

## Passo 4 — Gravar o SSD SATA de Destino

1. Conecte o **SSD SATA reserva** ao seu PC Linux.
2. Confirme o dispositivo de disco inteiro (ex.: `/dev/sdb`, **nunca** `/dev/sdb1`):
   ```bash
   lsblk -o NAME,SIZE,FSTYPE,LABEL,MODEL,MOUNTPOINTS
   ```
3. Execute o script de gravação:
   ```bash
   sudo ./scripts/flash_pa200_ssd.sh /dev/sdb
   ```
4. Quando solicitado sobre a memória RAM:
   * Pressione **`Enter`** (ou `1`) para **Auto-detect (`mem=0`)** *(padrão — usa toda a RAM de 4 GB ou 8 GB informada pelo U-Boot)*.
   * Ou escolha `2` (**4 GB**) / `3` (**8 GB**) — ou informe diretamente `--ram auto`, `--ram 4` ou `--ram 8`.
   * O script aplica o patch na `CMDLINE:` embutida diretamente em `/boot/vmlinux.oct2-mp` no SSD.
5. Revise o resumo exibido e digite **`YES-PA200`** para confirmar.

**Layout criado no SSD:**
* **Partição 1 (`/dev/sdX1`, `128 MiB`, `ext3` clássico sem extents/64bit/metadata_csum):** Contém `/boot/vmlinux.oct2-mp`, carregado automaticamente pelo U-Boot 2012 (`ide 2:1`).
* **Partição 2 (`/dev/sdX2`, restante do disco, `ext4`):** Raiz gravável completa do NethSecurity (`/`, ~14,4 GiB em SSD de 16 GB).

6. Ao exibir `SUCCESS!`, desconecte o SSD com segurança.

---

## Passo 5 — Remontar e Ligar o PA-200

1. Parafuse o SSD gravado no suporte interno do PA-200 e reconecte os cabos SATA de dados e energia.
2. Recoloque a tampa metálica e os parafusos.
3. *(Recomendado no primeiro boot)* Conecte o cabo console na porta RJ-45 **Console** frontal e abra o terminal em **`9600` baud, `8-N-1`, sem controle de fluxo**:
   ```bash
   picocom -b 9600 /dev/ttyUSB0
   # ou: minicom -D /dev/ttyUSB0 -b 9600
   ```
4. Ligue o cabo de energia.
5. Acompanhe a inicialização:
   * O U-Boot exibirá `** Bad partition - ide 2:6 **` — **comportamento esperado e normal**, que aciona o fallback automático para `ide 2:1 /boot/vmlinux.oct2-mp` após os 5 segundos de contagem.
   * O LED frontal **`STATUS`** acende em âmbar durante o boot e muda para **verde sólido** quando o NethSecurity estiver pronto.
   * Após ~60–85 segundos aparecerá o prompt `NethSec login:`.

---

## Passo 6 — Acessar a Web UI do NethSecurity, SSH e CLI Estilo VyOS

### Mapeamento Padrão das Portas Frontais

| Porta Física | Interface Linux | PHY / Velocidade | Zona / Papel Padrão |
| :--- | :--- | :--- | :--- |
| **MGMT** (RJ-45 isolada ao lado da USB) | `mgmt0` | Broadcom BCM5241 (10/100) | **LAN** (`br-lan`, `192.168.1.1/24`) |
| **Porta 1** (mais à esquerda do bloco de 4) | `lan0` | Marvell 88E1240 (10/100/1000) | **WAN** (cliente DHCP) |
| **Porta 2** | `lan1` | Marvell 88E1240 (10/100/1000) | **LAN** (`br-lan`, `192.168.1.1/24`) |
| **Porta 3** | `lan2` | Marvell 88E1240 (10/100/1000) | **LAN** (`br-lan`, `192.168.1.1/24`) |
| **Porta 4** | `lan3` | Marvell 88E1240 (10/100/1000) | **LAN** (`br-lan`, `192.168.1.1/24`) |

### 1. Interface Web do NethSecurity
1. Conecte seu computador na porta **`MGMT`**, **`lan1`**, **`lan2`** ou **`lan3`** (receberá IP via DHCP na faixa `192.168.1.0/24`).
2. Conecte seu link de internet na porta **`lan0`** (WAN).
3. Acesse **`https://192.168.1.1`** (ou **`https://192.168.1.1:9090`**) no navegador e aceite o certificado autoassinado.
4. Faça login com as credenciais padrão do NethSecurity:
   * **Usuário:** `root`
   * **Senha:** `Nethesis,1234` *(altere imediatamente no primeiro acesso)*

### 2. SSH, CLI Operacional (`pa200-cli`) e Roteamento Dinâmico FRR (`vtysh`)
```bash
ssh root@192.168.1.1
```
Comandos operacionais integrados:
```sh
pa200-cli show system        # Modelo, versão NethSecurity, CPUs dual-core, RAM e disco
pa200-cli show hardware      # Temperaturas W83792G/JC42, RPM dos coolers, 11 LEDs CPLD, PCIe/USB
pa200-cli show interfaces    # Velocidade, link e MACs de fábrica em mgmt0/lan0..lan3
pa200-cli show services      # Status do NethSecurity, FRR, Qosify, Snort3, Netifyd e Fan
pa200-cli show ip route      # Tabela de rotas do kernel + resumo FRR
```
Para configurar **BGP, OSPF, RIP e BFD** no estilo VyOS/Cisco via **FRRouting (`vtysh`)**:
```sh
# Habilite os daemons desejados em /etc/frr/daemons (zebra e staticd já vêm ativos)
sed -i 's/^bgpd=no/bgpd=yes/; s/^ospfd=no/ospfd=yes/' /etc/frr/daemons
/etc/init.d/frr restart

# Abra o shell interativo do FRR
vtysh
```

### 3. Opcional: Habilitar a Interface LuCI
O LuCI já vem pré-instalado junto ao NethSecurity e pode ser habilitado a qualquer momento:
```sh
uci set ns-ui.config.luci_enable=1
uci commit ns-ui
/etc/init.d/ns-ui restart
```

### 4. Controle Térmico Dual-Fan (`pa200-fancontrol`)
```sh
uci set pa200_fan.main.mode='auto'          # Cooler primário FAN2: auto | quiet | full
uci set pa200_fan.main.fan1_mode='always'   # Cooler auxiliar FAN1 (modo DC, padrão: always): always | auto | off
uci set pa200_fan.main.fan1_on_temp='55'    # Temperatura (°C) de acionamento quando fan1_mode='auto'
uci commit pa200_fan
/etc/init.d/pa200-fancontrol restart
```

---

## Passo 7 — Atualização via USB, RootFS Híbrido em USB e Instalação sem Abrir o Chassi (`v0.3.0`)

### A. Atualização Automática via Pendrive USB (*Plug-and-Provision*)
Para atualizar um PA-200 que já esteja rodando nosso NethSecurity sem precisar abrir o gabinete nem usar SSH:
1. Prepare um pendrive no PC Linux:
   ```bash
   sudo ./scripts/prepare_pa200_usb.sh /dev/sdX upgrade
   # Adicione --clean para zerar configurações (sysupgrade -n)
   ```
2. Espete o pendrive na porta USB frontal do PA-200:
   * O `pa200-usb-provision` valida automaticamente `SHA256SUMS`, `gzip -t` e `sysupgrade -T`.
   * O LED frontal **`STATUS`** pisca em âmbar durante a atualização, renomeia o marcador `PA200-AUTO-UPGRADE` para `.DONE` (evitando loop), grava o log em `pa200-usb-upgrade.log` no pendrive e reinicia na nova versão.
   * Alternativa manual via SSH: `pa200-cli show usb` e `pa200-cli usb-upgrade`.

### B. Instalação sem Abrir o Chassi via U-Boot TFTP + USB (ou HTTP)
Se quiser sobrescrever o SSD interno **sem abrir a tampa metálica** (requer cabo console serial + servidor TFTP no PC + acesso ao prompt do `U-Boot 4.1.6.0-7`):
1. Prepare um pendrive (em `ext4`, suportando backup >4 GB do PAN-OS):
   ```bash
   sudo ./scripts/prepare_pa200_usb.sh /dev/sdX installer
   ```
2. Disponibilize `nethsecurity-8.8.1-octeon-generic-paloalto_pa200-installer-initramfs.elf` em um servidor TFTP conectado à porta **`MGMT`** do PA-200.
3. Interrompa o U-Boot no console serial (`9600 8-N-1`) e carregue o instalador em RAM:
   ```text
   setenv ipaddr 192.168.1.1
   setenv serverip 192.168.1.10
   tftpboot 0x20000000 nethsecurity-8.8.1-octeon-generic-paloalto_pa200-installer-initramfs.elf
   bootoctlinux 0x20000000
   ```
4. Ao entrar no shell do instalador em RAM, conecte o pendrive na porta USB frontal e execute:
   ```sh
   pa200-install
   # Ou instale direto via HTTP na rede sem pendrive:
   # pa200-install --source http://192.168.1.10:8000 --ram auto
   ```
   O `pa200-install` oferece fazer **backup completo do SSD original do PAN-OS** direto para o pendrive (`pa200_original_panos.img.gz`) antes de particionar `/dev/sda` e gravar o NethSecurity.

### C. Boot Híbrido (Kernel no SSD `/dev/sda1`, RootFS em Mídia USB)
```bash
sudo ./scripts/prepare_pa200_usb.sh /dev/sdY rootfs
# Use o PARTUUID exibido para apontar o kernel do SSD para o rootfs USB:
sudo ./scripts/flash_pa200_ssd.sh /dev/sdX --ram auto --root PARTUUID=<uuid-exibido>
```

---

## Como Voltar ao PAN-OS Original

Como a flash NOR do U-Boot **nunca foi alterada**:
1. Desligue e desconecte a energia do PA-200.
2. Recoloque o SSD Virtium original do PAN-OS (ou restaure `~/pa200_original_panos.img.gz` em um SSD de 16 GB com `gunzip -c ~/pa200_original_panos.img.gz | sudo dd of=/dev/sdX bs=4M status=progress`).
3. Ligue o equipamento — o PAN-OS original voltará exatamente como de fábrica.
