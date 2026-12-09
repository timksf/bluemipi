# bluemipi

A MIPI CSI-2 receiver in Bluespec SystemVerilog with a device-agnostic core, AXI4-Stream video, and AXI4-Lite
registers built with [BlueCSR](https://github.com/timksf/bluecsr). The 7-series HR front end uses the XAPP894
resistor network. The UltraScale+ front end uses IBUFDS_DPHY.

- 1, 2, or 4 data lanes with runtime lane mapping, polarity, and active lane count
- Per-lane D-PHY low-power tracking with sync search during HS bursts after the settle time
- Single-bit header ECC correction, payload CRC, EoT abort, and lane timeout
- UG934 video output with virtual channel and data type filtering
- Frame start/end, line count, and line length checks with an eight-source interrupt
- Optional counters, last packet registers, and debug snapshot

![Block diagram](docs/figures/block-diagram.drawio.svg)

- [Receiver design](docs/receiver.md)
- [Register map](docs/registers.md)
- [Editable diagram](docs/figures/block-diagram.drawio)
- [Export script](docs/figures/export.py)

## Build

```sh
git submodule update --init --recursive
nix develop ./nix
make -C hdl test                                     # all Bluesim tests
make -C hdl sim RUN_TEST=TestCsi2L2                   # one test
make -C hdl verilog LANES=2 STATS=1                   # hdl/build/mkMipiCsi2RxS7/verilog
make -C hdl verilog TECH=xilinx/ultrascale_plus       # mkMipiCsi2RxUsp
make -C hdl verilog TOP_MODULE=mkMipiCsi2RxBytes      # or mkCsi2CoreTop
make -C hdl utilization                              # Vivado utilization for TOP_MODULE
make -C hdl csr_docs                                 # regenerate docs/registers.md
```

The Verilog and utilization targets accept LANES (1, 2, 4), STATS and DEBUG (0 or 1), AXIS_DEPTH, ACLK_MHZ,
LP_FILTER, and TAPS. Add bsc's lib/Verilog and the bluetech RTL directories to the Verilog search path.

In a BSVTools project, set TECH to xilinx/series7 or xilinx/ultrascale_plus, include BlueMipi.mk, and use
`import BlueMipi :: *;`. BlueMipi.mk prefers the project's copies of BlueCSR and bluetech.

## Utilization

Vivado 2025.2 out-of-context results after opt_design for the XC7A200T-2 and Kria K26 (XCK26-2LV). Full receiver
builds use two lanes unless noted, AXI4-Lite registers, and a 512-event AXI4-Stream FIFO. Setup timing is met at
125 MHz aclk and 400 MHz HS clock.

| Build | XC7A200T LUTs | FFs | BRAM36 | XCK26 LUTs | FFs | BRAM36 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| STATS=1 | 3397 | 2304 | 2 | 2889 | 2299 | 2 |
| STATS=0 | 1421 | 1558 | 2 | 1348 | 1550 | 2 |
| bare packet core, 2 lanes | 618 | 362 | 0 | 664 | 357 | 0 |
| 4 lanes, STATS=1 | 3932 | 2679 | 3 | 3347 | 2672 | 3 |
| bare packet core, 4 lanes | 918 | 494 | 0 | 995 | 500 | 0 |

## Layout

```
bluemipi/
├── BlueMipi.mk               BSVTools makefile include
├── hdl/
│   ├── src/                  receiver core and BlueMipi.bsv
│   │   ├── synth/            Verilog tops and Vivado script
│   │   └── xilinx/           7-series and UltraScale+ front ends
│   └── test/                 Bluesim tests, stimulus and register doc generators
├── docs/                     receiver design, register map, and diagrams
├── dep/                      bluecsr, bluetech, BSVTools
└── nix/                      development shell flake
```

[MIT license](LICENSE).
