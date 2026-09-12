# =============================================================================
#                 BIOS BUILD RULES
# =============================================================================

bios: $(BIOS_BIN)

$(BIOS_BIN): $(SRCS)
	@mkdir -p $(BUILD)
	$(ASM) $(ASM_FLAGS) $(SRC)/entry.asm -o $@
	@size=$$(stat -c %s $@); \
	echo "[IPO_BIOS] Binary generated: $@ ($$size bytes)"; \
	if [ $$size -gt 32768 ]; then \
		echo "ERROR: bios.bin exceeds 32KB limit ($$size bytes)!" >&2; \
		exit 1; \
	fi

# Build bootable ROM embedding this bios for standalone execution / testing
$(BIOS_ROM): $(BIOS_BIN) $(BUILD)/stub_boot_firmware.bin $(TOOLS)/build_bios.sh
	$(TOOLS)/build_bios.sh $(BIOS_BIN) $(BUILD)/stub_boot_firmware.bin $@

# Build customized ROM embedding this bios into specified Boot Firmware / RAM boot
$(RUN_ROM): $(BIOS_BIN) $(TOOLS)/build_bios.sh
	@rom_target="$(ROM_BIN)"; \
	if [ -d "$$rom_target" ]; then \
		if [ -f "$$rom_target/build/boot_firmware_template.bin" ]; then \
			rom_target="$$rom_target/build/boot_firmware_template.bin"; \
		elif [ -f "$$rom_target/build/boot_firmware.bin" ]; then \
			rom_target="$$rom_target/build/boot_firmware.bin"; \
		else \
			echo "[IPO_BIOS] Building Boot Firmware in $$rom_target..."; \
			$(MAKE) -C "$$rom_target" boot_firmware || exit 1; \
			rom_target="$$rom_target/build/boot_firmware_template.bin"; \
		fi; \
	fi; \
	if [ ! -f "$$rom_target" ]; then \
		if [ "$$rom_target" = "../IPO_Boot_Firmware/build/boot_firmware_template.bin" ] && [ -d "../IPO_Boot_Firmware" ]; then \
			echo "[IPO_BIOS] Building IPO_Boot_Firmware..."; \
			$(MAKE) -C ../IPO_Boot_Firmware boot_firmware || exit 1; \
		fi; \
	fi; \
	if [ ! -f "$$rom_target" ]; then \
		echo "ERROR: Boot Firmware / RAM boot image '$$rom_target' not found!" >&2; \
		echo "Usage: make run [BOOT_FIRMWARE=path/to/boot_firmware.bin] [OS=path/to/os.img]" >&2; \
		exit 1; \
	fi; \
	$(TOOLS)/build_bios.sh $(BIOS_BIN) "$$rom_target" $@

# -----------------------------------------------------------------------------
# Standalone Testing Artifacts
# -----------------------------------------------------------------------------
$(BUILD)/stub_boot_firmware.bin: $(TESTS)/stub_boot_firmware.asm
	@mkdir -p $(BUILD)
	$(ASM) -f bin -o $@ $<

$(BUILD)/stub_mbr.bin: $(TESTS)/stub_mbr.asm
	@mkdir -p $(BUILD)
	$(ASM) -f bin -o $@ $<

$(TEST_MBR): $(BUILD)/stub_mbr.bin
	@mkdir -p $(BUILD)
	cp $< $@
	truncate -s 1M $@

$(TEST_ROM): $(BIOS_BIN) $(BUILD)/stub_boot_firmware.bin $(TOOLS)/build_bios.sh
	$(TOOLS)/build_bios.sh $(BIOS_BIN) $(BUILD)/stub_boot_firmware.bin $@

test: $(TEST_ROM) $(TEST_MBR)
	$(TESTS)/run_qemu_test.sh $(TEST_ROM) $(TEST_MBR)

.PHONY: bios test

