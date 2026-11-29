# bluemipi

A MIPI CSI-2 receiver with D-PHY low-power state tracking in Bluespec SystemVerilog. The receiver core is
device-agnostic: a front end delivers deserialized bytes per lane, and the receiver outputs AXI4-Stream video with
an AXI4-Lite register block ([BlueCSR](https://github.com/timksf/bluecsr)). Front ends for 7-series HR banks (XAPP894
resistor network, verified) and UltraScale+ D-PHY inputs (IBUFDS_DPHY, e.g. Kria, not yet tested on hardware) are included.

- 1, 2 or 4 data lanes, lane map, per-lane polarity and the active lane count set at run time
- D-PHY LP state machine per lane: the sync search runs only inside HS bursts, after the HS settle time
- Header ECC with single-bit correction, payload CRC, EoT abort, lane timeout
- AXI4-Stream video (UG934) with a virtual channel and data type filter
- Frame checks (frame start/end pairing, line count, line length), interrupt with eight sources
- Optional statistics (counters, last packet registers) and debug snapshot, so a minimal build stays small

![Block diagram](docs/figures/block-diagram.drawio.svg)

Details: [receiver](docs/receiver.md), [registers](docs/registers.md). Diagram source: [block-diagram.drawio](docs/figures/block-diagram.drawio), exported with `docs/figures/export.py` (draw.io CLI); the `.drawio.svg` also opens in draw.io.

## Build

```sh
git submodule update --init --recursive
nix develop ./nix
make -C hdl test                       # all Bluesim tests
make -C hdl verilog LANES=2 STATS=1    # Verilog tops in hdl/build/verilog, TECH=xilinx/ultrascale_plus for the US+ top
make -C hdl utilization                # out-of-context Vivado utilization (Vivado on PATH)
make -C hdl csr_docs                   # regenerate docs/registers.md
```

`make verilog` options: `LANES` (1, 2, 4), `STATS` (0, 1), `DEBUG` (0, 1), `AXIS_DEPTH`, `ACLK_MHZ`, `LP_FILTER`,
`TAPS`. Each output directory holds the top modules and the bsc library modules they use.

From Bluespec: include `BlueMipi.mk` in a BSVTools project (set `TECH := xilinx/series7` or `xilinx/ultrascale_plus`
for the front end) and `import BlueMipi :: *;`. It adds the sources, BlueCSR and bluetech, preferring the project's own copies.

## Utilization

Out of context on an XC7A200T-2 (Vivado 2025.2, post opt_design), two lanes unless noted, with the 7-series front end, the
register block on AXI4-Lite and a 512 event AXI4-Stream FIFO; timing met at 125 MHz aclk and 400 MHz HS clock:

| Build | LUTs | FFs | BRAM36 |
| --- | ---: | ---: | ---: |
| `STATS=1` | 3397 | 2304 | 2 |
| `STATS=0` | 1421 | 1558 | 2 |
| bare packet core, 2 lanes | 618 | 362 | 0 |
| 4 lanes, `STATS=1` | 3932 | 2679 | 3 |
| bare packet core, 4 lanes | 918 | 494 | 0 |

## Layout

```
hdl/src/                  device-agnostic Bluespec, BlueMipi.bsv is the single import
hdl/src/xilinx/series7/   7-series front end DphyRx7, on the search path for TECH = xilinx/series7
hdl/src/xilinx/ultrascale_plus/  UltraScale+ front end DphyRxUsp, for TECH = xilinx/ultrascale_plus
hdl/top/                  Verilog tops mkMipiCsi2RxS7, mkMipiCsi2RxUsp, mkMipiCsi2RxBytes, mkCsi2CoreTop
hdl/test/                 Bluesim tests, stimulus generator csi2_stim.py, register doc generator
hdl/script/               out-of-context Vivado script
docs/                     receiver description, register table, figures/ (draw.io source and export)
dep/                      bluecsr, bluetech, BSVTools
```

MIT licensed.
