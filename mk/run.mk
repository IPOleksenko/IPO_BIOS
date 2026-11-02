# =============================================================================
#                 EMULATION / RUN TARGET
# =============================================================================

run: $(TARGET_BIN)
ifneq ($(ROM_BIN),)
	@echo "================================================================="
	@echo "[IPO_BIOS] Launching QEMU with bios image"
	@echo "[IPO_BIOS] Embedded Boot Firmware: $(ROM_BIN)"
ifneq ($(OS_IMAGE),)
	@if [ ! -f "$(OS_IMAGE)" ]; then \
		echo "ERROR: OS storage media '$(OS_IMAGE)' not found!" >&2; \
		exit 1; \
	fi
	@echo "[IPO_BIOS] Booting OS from storage media: $(OS_IMAGE)"
endif
	@echo "================================================================="
else ifneq ($(OS_IMAGE),)
	@if [ ! -f "$(OS_IMAGE)" ]; then \
		echo "ERROR: OS storage media '$(OS_IMAGE)' not found!" >&2; \
		exit 1; \
	fi
	@echo "================================================================="
	@echo "[IPO_BIOS] Launching QEMU with bios image"
	@echo "[IPO_BIOS] Booting OS from storage media: $(OS_IMAGE)"
	@echo "================================================================="
else
	@echo "================================================================="
	@echo "[IPO_BIOS] Launching QEMU with bios image (standalone)"
	@echo "[IPO_BIOS] Tip: To embed Boot Firmware:  make run BOOT_FIRMWARE=path/to/boot_firmware.bin"
	@echo "[IPO_BIOS] Tip: To boot an OS image: make run OS=path/to/os.img"
	@echo "================================================================="
endif
	$(QEMU) $(QEMU_FLAGS)

.PHONY: run
