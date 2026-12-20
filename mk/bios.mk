# BIOS build rules

bios: $(BIOS_BIN)

# Assemble raw bios payload (max 32 KiB)
$(BIOS_PAYLOAD): $(SRCS)
	@mkdir -p $(BIN)
	$(ASM) $(ASM_FLAGS) $(SRC)/entry.asm -o $@
	@size=$$(stat -c %s $@); \
	echo "[IPO_BIOS] BIOS payload generated: $@ ($$size bytes)"; \
	if [ $$size -gt 57344 ]; then \
		echo "ERROR: bios.bin exceeds 56 KiB bank slot limit ($$size bytes)!" >&2; \
		exit 1; \
	fi

ifneq ($(ROM_BIN),)
.PHONY: $(BIOS_BIN)
endif

# Build final ROM image for emulation or flash chips
$(BIOS_BIN): $(BIOS_PAYLOAD) $(TOOLS)/build_rom.py
	@mkdir -p $(BUILD)
	@rom_target="$(ROM_BIN)"; \
	if [ -n "$$rom_target" ]; then \
		if [ ! -f "$$rom_target" ]; then \
			echo "ERROR: Boot Firmware image '$$rom_target' not found!" >&2; \
			exit 1; \
		fi; \
		$(PYTHON) $(TOOLS)/build_rom.py $(BIOS_PAYLOAD) $@ --boot-firmware "$$rom_target"; \
	else \
		$(PYTHON) $(TOOLS)/build_rom.py $(BIOS_PAYLOAD) $@; \
	fi

.PHONY: bios
