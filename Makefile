# IPO_BIOS top-level build rules

.DEFAULT_GOAL := all

include mk/config.mk
include mk/bios.mk
include mk/run.mk
include mk/clean.mk

all: bios

.PHONY: all bios run clean
