# BlueMIPI: MIPI CSI-2 receiver with D-PHY front ends
#
#   make test           all Bluesim tests (stimulus from test/csi2_stim.py)
#   make sim RUN_TEST=TestCsi2L2 BUILDDIR=build/sim_csi2_l2      one test, BSVTools
#   make verilog        build/verilog: the front end top of TECH (mkMipiCsi2RxS7 for xilinx/series7, mkMipiCsi2RxUsp for
#                       xilinx/ultrascale_plus), mkMipiCsi2RxBytes, mkCsi2CoreTop and the modules they use
#   make utilization    out-of-context Vivado utilization of the Verilog tops, build/utilization
#   make csr_docs       regenerate docs/registers.md
#
# Verilog configuration (make verilog / utilization):
#   LANES       built data lanes, 1, 2 or 4
#   STATS       1: event counters and last packet registers in the register map
#   DEBUG       1: lane timeout snapshot (only reachable from Bluespec)
#   AXIS_DEPTH  AXI4-Stream FIFO, events (block RAM)
#   ACLK_MHZ    aclk frequency, for the byte clock measurement
#   LP_FILTER   LP glitch filter, aclk cycles
#   TAPS        input delay after reset
LANES      ?= 2
STATS      ?= 1
DEBUG      ?= 0
AXIS_DEPTH ?= 512
ACLK_MHZ   ?= 125
LP_FILTER  ?= 2
TAPS       ?= 13

TOP_MODULE=mkMipiCsi2RxS7
MAIN_MODULE=MipiCsi2Rx
TESTBENCH_MODULE=mkTestbench
IGNORE_MODULES=mkTestbench
TESTBENCH_FILE=test/Testbench.bsv
TEST_DIR=$(CURDIR)/test

-include .bsv_tools
BSV_TOOLS ?= $(abspath $(CURDIR)/../dep/BSVTools)
VIVADO_ADD_PARAMS := ''
CONSTRAINT_FILES := ''
EXTRA_BSV_LIBS:=
EXTRA_LIBRARIES:=
RUN_FLAGS:=

PROJECT_NAME=BlueMipi

ifeq ($(RUN_TEST),)
RUN_TEST=TestCsi2L2
endif

EXTRA_FLAGS=-D "RUN_TEST=$(RUN_TEST)" -D "TESTNAME=mk$(RUN_TEST)"
EXTRA_FLAGS+=-show-schedule -D "BSV_TIMESCALE=1ns/1ps"
# the register map of the receiver needs more elaboration steps than the default
EXTRA_FLAGS+=-steps-max-intervals 120

CXX_NO_OPT := 1

TECH ?= xilinx/series7

# the Verilog top with the front end of TECH, and the part for make utilization
ifeq ($(TECH),xilinx/ultrascale_plus)
FE_TOP ?= MipiCsi2RxUsp
PART   ?= xcku3p-ffvb676-2-e
else
FE_TOP ?= MipiCsi2RxS7
PART   ?= xc7a200tfbg484-2
endif

include $(CURDIR)/libraries/*/*.mk
include $(CURDIR)/../BlueMipi.mk
include $(BSV_TOOLS)/scripts/rules.mk

lib_path := $(subst $(SPACE),:,$(EXTRA_BSV_LIBS))
bsc_lib  := $(shell $(BSV) -help 2>&1 | sed -n 's/^Bluespec directory: //p')/Verilog

ifeq ($(filter $(LANES),1 2 4),)
$(error LANES must be 1, 2 or 4)
endif
bool = $(if $(filter 1,$(1)),True,False)

.PHONY: stimulus test verilog utilization csr_docs

stimulus:
	python3 test/csi2_stim.py > /dev/null

# name:lanes of the expected events, 0 for tests that check themselves
SIM_TESTS := TestCsi2L1:1 TestCsi2L2:2 TestCsi2L4:4 TestCsi2L4m2:2 TestDphyLp:0 TestCsi2Axis:0 TestMipiCsi2Rx:0 TestMipiCsi2RxMin:0

test: stimulus
	@mkdir -p build/logs
	@fail=0; for t in $(SIM_TESTS); do \
	    name=$${t%%:*}; n=$${t##*:}; log=build/logs/$$name.log; \
	    if $(MAKE) --no-print-directory RUN_TEST=$$name BUILDDIR=build/sim_$$name sim > $$log 2>&1; then \
	        if [ $$n != 0 ]; then python3 test/csi2_stim.py --check $$log $$n || fail=1; \
	        else echo "$$name: $$(grep -E '^PASS' $$log | tail -1)"; fi; \
	    else echo "$$name: FAILED, see $$log"; fail=1; fi; \
	done; exit $$fail

# the configuration is a generated package, replaced only when it changes so bsc -u keeps its results
gen_cfg = package MipiCsi2RxConfig;\n\nimport MipiCsi2Rx :: *;\n\ntypedef $(LANES) MipiLanes;\n\nMipiCsi2RxCfg_t mipi_cfg = MipiCsi2RxCfg_t { lp_filter: $(LP_FILTER), ms_cycles: $(ACLK_MHZ)000, axis_depth: $(AXIS_DEPTH), taps: $(TAPS), stats: $(call bool,$(STATS)), debug: $(call bool,$(DEBUG)) };\n\nendpackage

verilog:
	@mkdir -p build/gen build/bo/$(TECH) build/verilog
	@printf '$(gen_cfg)\n' > build/gen/MipiCsi2RxConfig.new
	@cmp -s build/gen/MipiCsi2RxConfig.new build/gen/MipiCsi2RxConfig.bsv || cp build/gen/MipiCsi2RxConfig.new build/gen/MipiCsi2RxConfig.bsv
	@find build/verilog -name '*.v' -o -name '*.use' | xargs -r rm -f
	$(BSV) -u -verilog -show-module-use $(EXTRA_FLAGS) -bdir build/bo/$(TECH) -info-dir build/bo/$(TECH) -vdir build/verilog \
	    -p build/gen:top:$(lib_path):+ -g mkMipiCsi2RxBytes top/MipiCsi2RxTop.bsv
	$(BSV) -u -verilog -show-module-use $(EXTRA_FLAGS) -bdir build/bo/$(TECH) -info-dir build/bo/$(TECH) -vdir build/verilog \
	    -p build/gen:top:$(lib_path):+ -g mk$(FE_TOP) top/$(FE_TOP).bsv
	$(BSV) -u -verilog -show-module-use $(EXTRA_FLAGS) -bdir build/bo/$(TECH) -info-dir build/bo/$(TECH) -vdir build/verilog \
	    -p build/gen:top:$(lib_path):+ -g mkCsi2CoreTop top/Csi2CoreTop.bsv
	@# each .use file lists the instantiated modules; the ones from the bsc and bluetech libraries are copied, with
	@# the library modules they instantiate in turn
	@todo="$$(sort -u build/verilog/*.use)"; while [ -n "$$todo" ]; do \
	    next=; \
	    for m in $$todo; do \
	        [ -f build/verilog/$$m.v ] && continue; \
	        for d in $(bsc_lib) $(VERILOGDIR_EXTRAS); do \
	            if [ -f $$d/$$m.v ]; then \
	                install -m 644 $$d/$$m.v build/verilog/; \
	                for w in $$(grep -owE '[A-Za-z_][A-Za-z0-9_]*' $$d/$$m.v | sort -u); do \
	                    [ "$$w" != "$$m" ] && [ -f $$d/$$w.v ] && next="$$next $$w"; \
	                done; \
	                break; \
	            fi; \
	        done; \
	    done; \
	    todo="$$next"; \
	done
	@echo "Verilog for TECH=$(TECH) LANES=$(LANES) STATS=$(STATS) DEBUG=$(DEBUG) in build/verilog"

utilization: verilog
	@mkdir -p build/utilization
	cd build/utilization && vivado -mode batch -nojournal -nolog -source ../../script/synth_ooc.tcl \
	    -tclargs $(abspath build/verilog) $(PART) mk$(FE_TOP) > vivado.log
	@for t in mk$(FE_TOP) mkMipiCsi2RxBytes mkCsi2CoreTop; do \
	    printf '%-18s ' $$t; grep -E '^\| (Slice LUTs\*?|CLB LUTs\*?|Slice Registers|CLB Registers|Block RAM Tile) ' build/utilization/$${t}_util.rpt | awk -F'|' '{printf "%s %s  ", $$2, $$3}'; echo; \
	done

csr_docs:
	@mkdir -p build/csr_docs
	$(BSV) -u -sim $(EXTRA_FLAGS) -bdir build/csr_docs -info-dir build/csr_docs -simdir build/csr_docs \
	    -p test:$(lib_path):+ -g mkDocMipi test/DocMipi.bsv
	$(BSV) -sim -e mkDocMipi -bdir build/csr_docs -simdir build/csr_docs -o build/csr_docs/doc
	cd build/csr_docs && ./doc
	cp build/csr_docs/registers.md ../docs/registers.md
