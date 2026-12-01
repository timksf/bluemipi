# BSVTools project for the BlueMIPI CSI-2 receiver.
#   make sim RUN_TEST=TestCsi2L2                one Bluesim test
#   make test                                   all Bluesim tests
#   make csr_docs                               regenerate docs/registers.md
#   make verilog                                Verilog of TOP_MODULE in build/<TOP_MODULE>/verilog
#   make utilization                            out-of-context Vivado utilization of TOP_MODULE (src/synth/script)
#   make verilog TECH=xilinx/ultrascale_plus    front end technology, xilinx/series7 by default (generic in Bluesim)
#   make verilog TOP_MODULE=mkMipiCsi2RxBytes   other tops in src/synth: mkMipiCsi2RxBytes, mkCsi2CoreTop

# build configuration of the tops (src/synth/Csi2RxConfig.bsv)
LANES      ?= 2
STATS      ?= 1
DEBUG      ?= 0
AXIS_DEPTH ?= 512
ACLK_MHZ   ?= 125
LP_FILTER  ?= 2
TAPS       ?= 13
CONFIG     := LANES STATS DEBUG AXIS_DEPTH ACLK_MHZ LP_FILTER TAPS

# the Xilinx cells are Verilog imports, Bluesim takes the generic ones
TECH ?= $(if $(filter VERILOG,$(SIM_TYPE)),xilinx/series7,generic)
ifeq ($(TECH),xilinx/ultrascale_plus)
TOP_MODULE ?= mkMipiCsi2RxUsp
PART       ?= xcku3p-ffvb676-2-e
else
TOP_MODULE ?= mkMipiCsi2RxS7
PART       ?= xc7a200tfbg484-2
endif

PROJECT_NAME     := BlueMipi
MAIN_MODULE      ?= synth/$(patsubst mk%,%,$(TOP_MODULE))
TESTBENCH_MODULE := mkTestbench
TESTBENCH_FILE   := test/Testbench.bsv
IGNORE_MODULES   := mkTestbench
TEST_DIR         := $(CURDIR)/test
RUN_TEST         ?= TestCsi2L2
SCRIPT           ?= $(CURDIR)/src/synth/script/synth_ooc.tcl

BUILDDIR ?= build/$(if $(filter VERILOG,$(SIM_TYPE)),$(TOP_MODULE),$(RUN_TEST))

-include .bsv_tools
BSV_TOOLS ?= $(abspath ../dep/BSVTools)

VIVADO_ADD_PARAMS :=
CONSTRAINT_FILES  :=
EXTRA_BSV_LIBS    := $(CURDIR)/src/synth
EXTRA_LIBRARIES   :=
RUN_FLAGS         :=
CXX_NO_OPT        := 1

# bsc_defines only cleans src, the tops depend on CONFIG as well
REBUILD_LIBRARIES := $(wildcard src/synth/*.bsv)

EXTRA_FLAGS := -D "RUN_TEST=$(RUN_TEST)" -D "TESTNAME=mk$(RUN_TEST)"
EXTRA_FLAGS += -show-schedule -D "BSV_TIMESCALE=1ns/1ps"
EXTRA_FLAGS += $(foreach v,$(CONFIG),-D $(v)=$($(v)))
# the register map of the receiver needs more elaboration steps than the default
EXTRA_FLAGS += -steps-max-intervals 120

include $(CURDIR)/libraries/*/*.mk
include $(CURDIR)/../BlueMipi.mk
include $(BSV_TOOLS)/scripts/rules.mk

# stimulus and expected events of the core and receiver tests
STIMULUS := test/data/csi2_rx.hex
$(STIMULUS): test/csi2_stim.py
	python3 $< > /dev/null

$(BUILDDIR)/$(OUTFILE): $(STIMULUS)

TESTS := TestCsi2L1 TestCsi2L2 TestCsi2L4 TestCsi2L4m2 TestDphyLp TestCsi2Axis TestCsi2Rx TestCsi2RxMin

.PHONY: test $(TESTS) csr_docs verilog utilization
test: $(TESTS)

$(TESTS):
	@mkdir -p build/$@
	@$(MAKE) --no-print-directory sim RUN_TEST=$@ > build/$@/sim.log 2>&1 || (tail build/$@/sim.log; exit 1)
	@python3 test/csi2_stim.py --check build/$@/sim.log

csr_docs:
	$(MAKE) --no-print-directory sim RUN_TEST=DocMipi
	cp build/DocMipi/registers.md ../docs/registers.md

verilog:
	$(MAKE) --no-print-directory SIM_TYPE=VERILOG directories compile_top

utilization:
	$(MAKE) --no-print-directory SIM_TYPE=VERILOG directories vivado_tcl
