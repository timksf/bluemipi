# SPDX-License-Identifier: MIT
# BSVTools library integration for BlueMIPI: the CSI-2 receiver, and the D-PHY front end of the selected TECH
# (bluetech, e.g. TECH := xilinx/series7).
ifndef BLUEMIPI_MK_INCLUDED
BLUEMIPI_MK_INCLUDED := 1

BLUEMIPI_ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
BLUEMIPI_SRC  := $(BLUEMIPI_ROOT)/hdl/src

# Prefer the project's libraries, falling back to bundled dependencies.
BLUEMIPI_BLUECSR_MK  := $(firstword $(wildcard $(CURDIR)/libraries/*/BlueCSR.mk) $(BLUEMIPI_ROOT)/dep/bluecsr/BlueCSR.mk)
BLUEMIPI_BLUETECH_MK := $(firstword $(wildcard $(CURDIR)/libraries/*/BlueTech.mk) $(BLUEMIPI_ROOT)/dep/bluetech/BlueTech.mk)
include $(BLUEMIPI_BLUECSR_MK)
include $(BLUEMIPI_BLUETECH_MK)

EXTRA_BSV_LIBS += $(BLUEMIPI_SRC) $(wildcard $(BLUEMIPI_SRC)/$(TECH))

$(info Adding BlueMIPI from $(BLUEMIPI_SRC))

endif
