#!/usr/bin/env bash
# build_bios.sh — Builds a 256KB test ROM combining stub_boot_firmware and bios.bin
#
# Arguments:
#   $1 = Path to bios.bin
#   $2 = Path to stub_boot_firmware.bin
#   $3 = Output test ROM file (e.g. build/test_rom.bin)

set -euo pipefail

FW_BIN="${1}"
BOOT_FIRMWARE_BIN="${2}"
OUTPUT_ROM="${3}"
ROMSIZE=262144
FW_OFFSET=196608   # 0x30000 (0xF000:0000)
STUB_OFFSET=260096 # 0x3F800 (0xF000:0xF800)

mkdir -p "$(dirname "$OUTPUT_ROM")"

if [ ! -f "$FW_BIN" ]; then
    echo "ERROR: BIOS binary '$FW_BIN' not found!" >&2
    exit 1
fi

if [ ! -f "$BOOT_FIRMWARE_BIN" ]; then
    echo "ERROR: Boot Firmware binary '$BOOT_FIRMWARE_BIN' not found!" >&2
    exit 1
fi

rom_input_size=$(stat -c %s "$BOOT_FIRMWARE_BIN")

if [ "$rom_input_size" -eq "$ROMSIZE" ]; then
    # Input is already a full 256KB Boot Firmware (e.g. IPO_Boot_Firmware)
    # Copy it to output and embed bios.bin at FW_OFFSET
    cp "$BOOT_FIRMWARE_BIN" "$OUTPUT_ROM"
    fw_size=$(stat -c %s "$FW_BIN")
    echo "[build_bios] Embedding BIOS: $FW_BIN ($fw_size bytes) into 256KB Boot Firmware at offset $FW_OFFSET (0x$(printf '%X' $FW_OFFSET))"
    dd if="$FW_BIN" of="$OUTPUT_ROM" bs=1 seek="$FW_OFFSET" conv=notrunc status=none
else
    # Input is a small boot_firmware stub (e.g. stub_boot_firmware.bin)
    # 1. Create 256KB filled with 0xFF
    python3 -c "import sys; sys.stdout.buffer.write(b'\xFF' * $ROMSIZE)" > "$OUTPUT_ROM"
    # 2. Embed bios.bin at FW_OFFSET
    dd if="$FW_BIN" of="$OUTPUT_ROM" bs=1 seek="$FW_OFFSET" conv=notrunc status=none
    # 3. Embed boot_firmware stub at STUB_OFFSET
    dd if="$BOOT_FIRMWARE_BIN" of="$OUTPUT_ROM" bs=1 seek="$STUB_OFFSET" conv=notrunc status=none
fi

echo "[build_bios] ROM created: $OUTPUT_ROM ($ROMSIZE bytes)"

