# =============================================================================
#                 BIOS BUILD RULES
# =============================================================================

bios: $(BIOS_BIN)

# 1. Compile pure bios payload (< 32 KB) conforming to Contract 1 & Contract 2
$(BIOS_BIN): $(SRCS)
	@mkdir -p $(BUILD)
	$(ASM) $(ASM_FLAGS) $(SRC)/entry.asm -o $@
	@size=$$(stat -c %s $@); \
	echo "[IPO_BIOS] BIOS payload generated: $@ ($$size bytes)"; \
	if [ $$size -gt 32768 ]; then \
		echo "ERROR: bios.bin exceeds 32KB payload limit ($$size bytes)!" >&2; \
		exit 1; \
	fi

ifneq ($(ROM_BIN),)
.PHONY: $(BIOS_ROM)
endif

# 2. Build bootable ROM image for QEMU emulation or hardware flashing
$(BIOS_ROM): $(BIOS_BIN) $(TOOLS)/build_rom.py
	@mkdir -p $(BUILD)
	@rom_target="$(ROM_BIN)"; \
	if [ -n "$$rom_target" ]; then \
		if [ ! -f "$$rom_target" ]; then \
			echo "ERROR: Boot Firmware image '$$rom_target' not found!" >&2; \
			exit 1; \
		fi; \
		$(PYTHON) $(TOOLS)/build_rom.py $(BIOS_BIN) $@ --boot-firmware "$$rom_target"; \
	else \
		$(PYTHON) $(TOOLS)/build_rom.py $(BIOS_BIN) $@; \
	fi

.PHONY: bios
