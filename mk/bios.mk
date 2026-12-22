# BIOS build rules

bios: $(BIOS_BIN)

# Assemble raw bios payload (max 56 KiB)
$(BIOS_PAYLOAD): $(SRCS)
	@mkdir -p $(BIN)
	$(ASM) $(ASM_FLAGS) $(SRC)/entry.asm -o $@
	@size=$$(stat -c %s $@); \
	echo "[IPO_BIOS] BIOS payload generated: $@ ($$size bytes)"; \
	if [ $$size -gt 57344 ]; then \
		echo "ERROR: bios.bin exceeds 56 KiB bank slot limit ($$size bytes)!" >&2; \
		exit 1; \
	fi

# Build 256 KiB ROM image
$(BIOS_BIN): $(BIOS_PAYLOAD) $(TOOLS)/build_rom.py
	@mkdir -p $(BUILD)
	$(PYTHON) $(TOOLS)/build_rom.py $(BIOS_PAYLOAD) $@

.PHONY: bios
