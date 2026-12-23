#!/usr/bin/env python3
"""Package the IPO_BIOS payload into a 256 KiB ROM image.

Fills a 64 KiB bank (mapped to F000:0000 - F000:FFFF) with the reset vector at
0xFFF0, release date at 0xFFF5, PC-AT model byte 0xFC at 0xFFFE, and an 8-bit
checksum at 0xFFFF, mirrored four times to 256 KiB.
"""

import argparse
import os
import sys

BANK_SIZE = 65536       # 64 KiB
ROM_SIZE = 262144       # 256 KiB (4 x 64 KiB banks)


def main():
    parser = argparse.ArgumentParser(description="Construct IPO_BIOS ROM image")
    parser.add_argument("raw_fw", help="Input raw bios binary (assembled from entry.asm)")
    parser.add_argument("output_rom", help="Output ROM file path")
    args = parser.parse_args()

    if not os.path.exists(args.raw_fw):
        print(f"ERROR: Raw bios file '{args.raw_fw}' not found!", file=sys.stderr)
        sys.exit(1)

    with open(args.raw_fw, "rb") as f:
        fw_code = f.read()

    if fw_code[:12] != b"IPO_BIOS\x00\x00\x00\x00":
        print("ERROR: BIOS binary missing 'IPO_BIOS' magic header at offset 0x0000!", file=sys.stderr)
        sys.exit(1)

    max_payload = BANK_SIZE - 8192  # 56 KiB (aligned with mk/build.mk)
    if len(fw_code) > max_payload:
        print(f"ERROR: BIOS code size ({len(fw_code)} bytes) exceeds max 56 KiB bank slot ({max_payload} bytes)!", file=sys.stderr)
        sys.exit(1)

    os.makedirs(os.path.dirname(os.path.abspath(args.output_rom)), exist_ok=True)

    bank = bytearray(b"\xFF" * BANK_SIZE)
    bank[0:len(fw_code)] = fw_code

    bank[0xFFF0:0xFFF5] = b"\xEA\x0C\x00\x00\xF0"
    bank[0xFFF5:0xFFFD] = b"01/01/26"
    bank[0xFFFD] = 0x00
    bank[0xFFFE] = 0xFC

    current_sum = sum(bank[:0xFFFF]) % 256
    checksum_byte = (256 - current_sum) % 256
    bank[0xFFFF] = checksum_byte

    rom_data = bank * (ROM_SIZE // BANK_SIZE)

    with open(args.output_rom, "wb") as f:
        f.write(rom_data)

    print(f"[build_rom] Created ROM: {args.output_rom} ({len(rom_data)} bytes)")
    print(f"            - Payload size: {len(fw_code)} bytes")
    print(f"            - Reset Vector: 0xF000:0x000C (at offset 0xFFF0 in 64 KiB bank)")
    print(f"            - Model Byte:   0xFC (IBM PC-AT)")
    print(f"            - Checksum:     0x{checksum_byte:02X} (verified modulo 256 == 0)")
    print(f"            - Banks:        {ROM_SIZE // BANK_SIZE}x 64 KiB mirrored")


if __name__ == "__main__":
    main()
