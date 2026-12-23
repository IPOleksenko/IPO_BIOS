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
ifneq ($(BOOT_FIRMWARE),)
	@bios_file="$(TARGET_BIN)"; tmp_bios=""; \
	trap 'if [ -n "$$tmp_bios" ]; then rm -f "$$tmp_bios"; fi' EXIT; \
	bios_size=$$(stat -c %s "$$bios_file"); \
	if [ "$$bios_size" -eq 262144 ]; then \
		tmp_bios=$$(mktemp /tmp/ipo-bios-bank.XXXXXX.bin); \
		dd if="$$bios_file" of="$$tmp_bios" bs=57344 count=1 status=none; \
		bios_file="$$tmp_bios"; \
	elif [ "$$bios_size" -gt 57344 ]; then \
		echo "ERROR: BIOS ROM '$$bios_file' ($$bios_size B) must be a 262144 B ROM image." >&2; \
		exit 1; \
	fi; \
	$(QEMU) $(QEMU_FLAGS) -device loader,file="$$bios_file",addr=0xFFFF0000,force-raw=on
else
	$(QEMU) $(QEMU_FLAGS)
endif

.PHONY: run
