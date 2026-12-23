# cocotb P0/P1 simulation Makefile (WSL Ubuntu: cocotb 2.1.0 + Icarus 12.0 + cocotbext-axi 0.1.28)
#
# Run from hw/soc/sim/cocotb (WSL path: /mnt/e/.../hw/soc/sim/cocotb):
#   make p0          cocotb environment smoke (p0_smoke/run.py)            -> TEST_RESULT P0 PASS
#   make p1          all 9 P1 tests in fixed order (p1_xxx/run.py --seed)  -> results_cocotb_p1.txt
#   make selftest    pure-Python lib self-test                             -> lib/SELFTEST.log
#   make rtlcheck    tmds_ref vs real tmds_encoder.v under cocotb          -> lib/rtl_checks/run_rtl.log
#   make p1-dir DIR=p1_cam_dma [SEED=n]   run a single P1 directory
#
# Environment:
#   SEED=20261222 (default, same as the P1 tests' own default seed)
#                  passed to every run.py as "--seed <SEED>"; override: make p1 SEED=7
#   PYTHON=python3
#
# P1 contract (see README.md): every p1_xxx/run.py runs with cwd=cocotb/, accepts
# --seed, writes its simulator/cocotb log to p1_xxx/run.log, prints exactly one
# line  TEST_RESULT P1-0x PASS|FAIL seed=<seed> cycles=<sim ns> wall_s=<x.xx> test=<dir>
# as its LAST stdout line and exits 0 (PASS) / 1 (FAIL).  lib/run_p1.py enforces
# this, flags missing dirs as MISSING and aggregates the 9 lines with timestamp/seed.

SHELL := /bin/bash
PYTHON ?= python3
SEED ?= 20261222
# NOTE: GNU make splits $(abspath ...) on whitespace and mangles the spaces in
# "/mnt/e/FPGA OBJ/SGM_4_PATH - dsh/..."; CURDIR preserves them.  Run make from
# this cocotb/ directory (as documented).  Always quote "$(COCOTB_DIR)".
COCOTB_DIR := $(CURDIR)

.PHONY: help p0 p1 selftest rtlcheck p1-dir

help:
	@echo "targets: p0 | p1 [SEED=n] | selftest | rtlcheck | p1-dir DIR=p1_xxx [SEED=n]"

p0:
	@cd "$(COCOTB_DIR)" && $(PYTHON) p0_smoke/run.py --seed $(SEED)

p1:
	@cd "$(COCOTB_DIR)" && $(PYTHON) lib/run_p1.py --seed $(SEED)

selftest:
	@cd "$(COCOTB_DIR)" && $(PYTHON) lib/selftest.py 2>&1 | tee lib/SELFTEST.log; exit $${PIPESTATUS[0]}

rtlcheck:
	@cd "$(COCOTB_DIR)" && $(PYTHON) lib/rtl_checks/run_rtl_check.py --seed $(SEED)

p1-dir:
	@if [ -z "$(DIR)" ]; then echo "usage: make p1-dir DIR=p1_cam_dma [SEED=20261222]"; exit 2; fi
	@cd "$(COCOTB_DIR)" && $(PYTHON) $(DIR)/run.py --seed $(SEED)
