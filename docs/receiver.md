# CSI-2 receiver

![Block diagram](figures/block-diagram.drawio.svg)

    HS pads -> front end (DphyFrontEnd_ifc, byte clock)        DphyRx7: IBUFDS -> IDELAYE2 -> ISERDESE2 1:8, BUFIO/BUFR /4
            -> mkCsi2Core (byte clock)                          lane map, sync search, lock/deskew, header, ECC, decode, CRC
            -> SyncBRAMFIFO -> classify -> frame checks, VC/DT filter -> Csi2Axis -> AXI4-Stream video
                                        -> decoded: every event, no backpressure
    LP levels -> DphyLp (control clock)                         stop / HS request / HS / escape per lane, armed -> core
                                                                hs_enable per lane, for switchable HS termination

## Packages

| Package | Constructor | Function |
| --- | --- | --- |
| `Csi2Core` | `mkCsi2Core#(snapshot)` | Packet core for n = 1, 2 or 4 built lanes, in the byte clock |
| `DphyLp` | `mkDphyLp#(filter)` | LP state per lane: synchronizer, glitch filter, settle time, armed |
| `Csi2Axis` | `mkCsi2Axis` | Events to AXI4-Stream video (UG934) |
| `Csi2Rx` | `mkCsi2Rx` | Receiver component |
| `Csi2RxRegs` | `csi2_rx_regs`, `csi2_rx_block` | Its register map, and both connected as one 256 byte CSR block |
| `DphyFrontEnd` | | `DphyFrontEnd_ifc`: bytes and input delays of a front end |
| `xilinx/series7/DphyRx7` | `mkDphyRx7` | 7-series HR bank front end (XAPP894 circuit) |
| `xilinx/ultrascale_plus/DphyRxUsp` | `mkDphyRxUsp` | UltraScale+ HP bank front end with IBUFDS_DPHY, HS and LP on the same pins (untested) |
| `BlueMipi` | | Single import of all but the front ends |

`mkCsi2Rx` keeps no software visible state: settings come in and single-cycle event strobes go out through a
`Ctrl_ifc` (the control plane convention of bluerf, `Ctrl.bsv`), and `csi2_rx_regs` holds the registers.
`Csi2RxCfg_t` selects the build:

| Field | Meaning |
| --- | --- |
| `lp_filter` | LP glitch filter, control clock cycles |
| `ms_cycles` | Control clock cycles per millisecond, for the byte clock measurement |
| `axis_depth` | AXI4-Stream FIFO depth in events (block RAM) |
| `taps` | Input delay after reset |
| `stats` | Event counters and last packet registers. Without them the map keeps controls, lane states, byte clock, frame check flags and the interrupt; the statistics offsets read zero |
| `debug` | Lane timeout snapshot (raw windows and lock state per lane) on `data.timeout` |

## Packet core

`mkCsi2Core` is a rigid pipeline of short stage rules, each register written by one stage:

1. Input: logical lane l from physical lane `lane_map[l]`, polarity, bit order.
2. Sync search per lane: a zero byte followed by 0xB8 at any bit offset in a window of four bytes.
3. Lock and deskew: all active lanes lock within one byte of each other and deliver aligned words until the
   decoder releases them, the burst ends or a lane times out. The release from stage 6 is the only loop.
4. Header assembly: the first four bytes; the header ends on a word boundary because the lane count divides 4.
5. ECC syndrome.
6. Decode: header verdict (single-bit correction), then each body word against a down counter of the remaining
   payload and CRC bytes.
7. CRC-16 over the payload, compared when its second byte arrives.
8. Output, merging the lane timeout and raw capture events.

With LP gating a lane locks only inside an armed burst and once per burst (CSI-2 1.3 section 9.7: every packet is
its own HS transmission); a burst that ends inside a packet is an EoT abort. Without it the search runs freely
(HS only, needs a sensor that does not toggle LP between packets). The active lane count (1, 2 or 4 up to the
build), the lane map and the per-lane polarity are run-time settings; an inverted lane also has its LP pair
swapped, the clock lane inversion only swaps its LP pair.

## D-PHY LP states

`DphyLp` leaves stop on LP-01, or directly on LP-00 since a shunt-loaded LP-01 can be too weak to see, and arms a
lane once LP-00 has lasted the settle time (`RX_LP_SETTLE`), until it returns to LP-11. LP-10 from stop is an
escape entry and does not arm. The settle time keeps the HS receivers' output during the LP-01/LP-00 bridge from
producing false syncs, and it must stay shorter than the HS-zero period: on a PA200T at 125 MHz (24 ns filter)
10 to 60 cycles work at 111 Mb/s and 2 to 16 at 420 and 672 Mb/s, the default is 12.

## Output and checks

- AXI4-Stream video (UG934): tdata = n bytes per beat, first byte in bits 7:0, tkeep, tlast at the end of every
  line, tuser[0] on the first beat of a frame, tid = data type, tdest = virtual channel. Long packets with a CRC
  error still leave and are counted.
- Filter: frame starts and long packets of the enabled virtual channels (`VC_EN`) pass when their data type equals
  `DT` in the `DT_MASK` bits (mask 0 passes all, DT 0x2B mask 0x3F passes only RAW10).
- Frame checks on the enabled channels: frame start inside a frame, frame end without start, line count
  (`EXPECT.LINES`), line length (`EXPECT.WC`, or equal to the first line of the frame). Lines are the long packets
  that pass the filter, so filter embedded data out before using the length check.
- Interrupt: `RX_IRQ_STATUS` (write one to clear) and `RX_IRQ_ENABLE` for frame start, frame end, ECC error, CRC
  error, frame error, lane timeout, EoT abort and overflow.

Register table: [registers.md](registers.md).

## 7-series front end

`mkDphyRx7` follows XAPP894: the clock lane through IBUFDS into BUFIO (ISERDESE2 CLK/CLKB) and BUFR /4 (byte
clock), each data lane through IBUFDS, IDELAYE2 (VAR_LOAD, taps from `RX_TAPS`) and ISERDESE2 DDR 1:8. The clock
lane must run during HS bursts (continuous or gated between packets both work). Outside the core:

- an IDELAYCTRL with a 200 MHz reference in the bank,
- HS pins as LVDS_25 without internal termination when the board has the XAPP894 shunts, LP pins as HSUL_12 with
  an internal VREF of 0.6 V (works in a 3.3 V bank, inputs only),
- `create_clock` on the HS clock pin and the byte clock domain asynchronous to the control clock.

## UltraScale+ front end (untested)

`mkDphyRxUsp` (in `xilinx/ultrascale_plus`, written for the Kria KV260 camera connectors, not yet run on hardware)
uses the D-PHY capable HP I/O: every pair, clock and data, goes through one IBUFDS_DPHY, which has the HS receiver
and both LP receivers on the same pins, so no resistor network and no separate LP pins are needed.

- Clock lane: HSRX_O -> BUFGCE (full rate, ISERDESE3 CLK and the inverted CLK_B) and BUFGCE_DIV /4 (byte clock,
  CLKDIV), both on the same source. The clock pair must be on a global clock capable pin pair.
- Data lanes: HSRX_O -> IDELAYE3 (DELAY_FORMAT COUNT, VAR_LOAD, 512 taps from `RX_TAPS`, EN_VTC low) -> ISERDESE3 DDR
  1:8 in component mode.
- LP: LPRX_O_P/N of every pair go to the receiver; its `hs_enable` (data lane in HS) and `clk_hs_enable` (clock lane
  reads LP-00 or HS) drive HSRX_DISABLE, which switches the HS receiver and its 100 Ω termination per lane, as D-PHY
  requires for LP-11 detection.
- Constraints: IOSTANDARD MIPI_DPHY_DCI on all pairs (the bank needs its DCI reference), `create_clock` on the clock
  pin (e.g. 2.19 ns for 912 Mb/s lanes) and the byte clock asynchronous to aclk. Compare the pin and termination
  properties with the XDC of AMD's MIPI CSI-2 RX Subsystem in the KV260 reference designs.

Checked: the Verilog top builds out of context on an XCKU3P (same HP I/O and clocking as the K26) with 3328 LUTs,
2299 registers, 2 BRAM, 3 DPHY_DIFFINBUF, 2 IDELAYE3, 2 ISERDESE3, BUFGCE and BUFGCE_DIV, and meets 125 MHz aclk and a
400 MHz HS clock. Not checked, first things to look at on hardware:

- the ISERDESE3 bit order: the front end passes Q[7:0] as the first bit in bit 0; if no header decodes, set
  `RX_CTRL.BIT_REVERSE`,
- whether IDELAYE3 in COUNT mode runs without an IDELAYCTRL in the design (UG571; add one as for 7-series otherwise),
- the tap range: COUNT taps are uncalibrated, sweep `RX_TAPS` as on the PA200T,
- the LP settle time `RX_LP_SETTLE` for the sensor's lane rate.

## Verilog tops

`Csi2RxConfig` takes the lanes and `Csi2RxCfg_t` from the make variables. `make verilog` generates one top, selected by
`TECH` or `TOP_MODULE`:

| Top | Clocks | Interface |
| --- | --- | --- |
| `mkMipiCsi2RxS7` | `aclk`/`aresetn`, `mipi_clk_p`/`mipi_clk_n` | `data_hs_p`/`data_hs_n`, `lp_clk`, `lp_data` (lane l {n, p} in bits 2l+1:2l), AXI4-Lite `csr_rd_*`/`csr_wr_*`, AXI4-Stream `axis_*`, `hs_enable`, `clk_hs_enable`, `irq`; the default `TECH=xilinx/series7` |
| `mkMipiCsi2RxUsp` | `aclk`/`aresetn`, `mipi_clk_p`/`mipi_clk_n` | `data_p`/`data_n` (HS and LP on the same pins), AXI4-Lite `csr_rd_*`/`csr_wr_*`, AXI4-Stream `axis_*`, `irq`; `make verilog TECH=xilinx/ultrascale_plus` |
| `mkMipiCsi2RxBytes` | `aclk`/`aresetn`, `byte_clk`/`byte_rst_n` | `byte_data` from any front end (lane l in bits 8l+7:8l, first bit in bit 8l), `taps` (9 bits per lane), otherwise as above |
| `mkCsi2CoreTop` | `CLK`/`RST_N` | the bare packet core, a utilization reference |

## Tests

`make test` runs all Bluesim tests:

- `TestCsi2L1`, `TestCsi2L2`, `TestCsi2L4`: free-running and LP-gated stimulus with fake syncs outside bursts, an
  aborted burst and four lane-skew patterns, compared event by event by `csi2_stim.py --check`.
- `TestCsi2L4m2`: two of four lanes through a lane map with two inverted lanes and junk on the unused lanes.
- `TestCsi2Rx`, `TestCsi2RxMin`: register access, two virtual channels, embedded data, a generic short
  packet, filter, frame checks and the interrupt, with and without statistics.
- `TestDphyLp`, `TestCsi2Axis`.

## Hardware

Verified on a PA200T-Starlite (XC7A200T, bank 13) with an OV5640 over two lanes: 0 CRC and ECC errors, 0 lane
timeouts with LP gating, 480 or 1080 lines per frame on the AXI4-Stream output at 111, 420 and 672 Mb/s per lane;
the filter, the frame checks and a gated clock lane work. The board integration lives in the PA200T repository.
