# SPDX-License-Identifier: MIT
# NethSecurity 8.8.1 (OpenWrt 25.12.5) for Palo Alto Networks PA-200

SHELL := /usr/bin/env bash
RAM   ?= auto
DEV   ?=

.PHONY: help check-deps prepare build menuconfig package flash clean

help:
	@echo "NethSecurity 8.8.1 (OpenWrt 25.12.5 / Linux 6.12) — Palo Alto Networks PA-200"
	@echo ""
	@echo "Targets:"
	@echo "  make check-deps            Verify host build dependencies"
	@echo "  make prepare               Clone OpenWrt 25.12.5 + NethSecurity 8.8.1, apply patches & configure"
	@echo "  make build [RAM=auto|4|8]  Full build and release packaging (default RAM=auto)"
	@echo "  make menuconfig            Prepare and open OpenWrt menuconfig"
	@echo "  make package               Collect compiled binaries into ./release/"
	@echo "  sudo make flash DEV=/dev/sdX [RAM=auto|4|8]  Flash target PA-200 SATA SSD"
	@echo "  make clean                 Remove ./work and ./release directories"

check-deps:
	./scripts/build_nethsec_pa200.sh --check-deps

prepare:
	./scripts/build_nethsec_pa200.sh --ram "$(RAM)" --prepare-only

build:
	./scripts/build_nethsec_pa200.sh --ram "$(RAM)"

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

clean:
	rm -rf work release
