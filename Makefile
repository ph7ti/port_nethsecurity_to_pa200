# SPDX-License-Identifier: MIT
# NethSecurity 8.8.1 (OpenWrt 25.12.5) for Palo Alto Networks PA-200

SHELL := /usr/bin/env bash
RAM   ?= auto
DEV   ?=
MODE  ?= upgrade

.PHONY: help check-deps prepare build build-all installer menuconfig package flash prepare-usb clean

help:
	@echo "NethSecurity 8.8.1 (OpenWrt 25.12.5 / Linux 6.12) — Palo Alto Networks PA-200"
	@echo ""
	@echo "Targets:"
	@echo "  make check-deps                               Verify host build dependencies"
	@echo "  make prepare                                  Clone OpenWrt 25.12.5 + NethSecurity 8.8.1, patch & configure"
	@echo "  make build [RAM=auto|4|8]                     Full NethSecurity build & release packaging"
	@echo "  make build-all [RAM=auto|4|8]                 Full NethSecurity build + TFTP/USB RAM installer ELF"
	@echo "  make installer                                Build standalone TFTP+USB RAM installer ELF (~14 MB)"
	@echo "  make menuconfig                               Prepare and open OpenWrt menuconfig"
	@echo "  make package                                  Collect compiled binaries into ./release/"
	@echo "  sudo make flash DEV=/dev/sdX [RAM=auto|4|8]   Flash target PA-200 SATA SSD"
	@echo "  sudo make prepare-usb DEV=/dev/sdX MODE=upgrade|installer|rootfs  Prepare PA-200 USB media"
	@echo "  make clean                                    Remove ./work, ./work-installer and ./release"

check-deps:
	./scripts/build_nethsec_pa200.sh --check-deps

prepare:
	./scripts/build_nethsec_pa200.sh --ram "$(RAM)" --prepare-only

build:
	./scripts/build_nethsec_pa200.sh --ram "$(RAM)"

build-all:
	./scripts/build_nethsec_pa200.sh --ram "$(RAM)" --with-installer

installer:
	./scripts/build_installer_initramfs.sh

menuconfig:
	./scripts/build_nethsec_pa200.sh --ram "$(RAM)" --menuconfig --prepare-only

package:
	./scripts/build_nethsec_pa200.sh --package-release

flash:
	@if [ -z "$(DEV)" ]; then \
		echo "ERROR: Specify target disk, e.g.: sudo make flash DEV=/dev/sdb"; \
		exit 1; \
	fi
	./scripts/flash_pa200_ssd.sh "$(DEV)" --ram "$(RAM)"

prepare-usb:
	@if [ -z "$(DEV)" ]; then \
		echo "ERROR: Specify target USB disk, e.g.: sudo make prepare-usb DEV=/dev/sdb MODE=upgrade"; \
		exit 1; \
	fi
	./scripts/prepare_pa200_usb.sh "$(DEV)" "$(MODE)"

clean:
	rm -rf work work-installer release
