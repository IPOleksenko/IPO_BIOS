# Emulator launch target

run: $(TARGET_BIN)
ifneq ($(BOOT_FIRMWARE),)
	@if [ ! -f "$(BOOT_FIRMWARE)" ]; then \
		echo "ERROR: Boot Firmware image '$(BOOT_FIRMWARE)' not found!" >&2; \
		exit 1; \
	fi
endif
ifneq ($(OS_IMAGE),)
	@if [ ! -f "$(OS_IMAGE)" ]; then \
		echo "ERROR: OS storage media '$(OS_IMAGE)' not found!" >&2; \
		exit 1; \
	fi
endif
	$(QEMU) $(QEMU_FLAGS)

.PHONY: run
