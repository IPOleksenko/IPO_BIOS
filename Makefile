# =============================================================================
# IPO_BIOS — BIOS-compatible
# =============================================================================

.DEFAULT_GOAL := all

include mk/config.mk
include mk/bios.mk
include mk/run.mk
include mk/clean.mk

all: bios $(BIOS_ROM)

.PHONY: all bios run test clean
