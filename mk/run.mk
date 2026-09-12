# =============================================================================
#                 EMULATION / RUN TARGET
# =============================================================================

run: $(BIOS_ROM)
ifneq ($(OS_IMAGE),)
	@if [ ! -f "$(OS_IMAGE)" ]; then \
		echo "ERROR: OS storage media '$(OS_IMAGE)' not found!" >&2; \
		exit 1; \
	fi
	@echo "================================================================="
	@echo "[IPO_BIOS] Launching QEMU with BIOS"
	@echo "[IPO_BIOS] Booting OS from storage media: $(OS_IMAGE)"
	@echo "================================================================="
else
	@echo "================================================================="
	@echo "[IPO_BIOS] Launching QEMU with BIOS (standalone)"
	@echo "[IPO_BIOS] Tip: To boot an OS image, use: make run OS=path/to/os.img"
	@echo "================================================================="
endif
	$(QEMU) $(QEMU_FLAGS)

.PHONY: run
