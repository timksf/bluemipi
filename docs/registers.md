MipiCsi2Rx MIPI CSI-2 receiver

| Address | Register | Register Description | Field | Bits | Access | Reset | Field Description |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 0x00 | RX_ID | Map identity | ID | [31:00] | RC | 0x43534932 | ASCII CSI2. |
| 0x04 | RX_CTRL | Receiver controls | ENABLE | [00:00] | RW | 0x1 | Enables sync search and packet decoding. |
|  |  |  | LP_GATE | [01:01] | RW | 0x1 | Lanes lock only inside LP-signalled HS bursts, once per burst. Zero searches continuously (HS only, needs a sensor without LP-11 between packets). |
|  |  |  | BIT_REVERSE | [02:02] | RW | 0x0 | Reverses the bit order of each deserialized byte. |
|  |  |  | AXIS_EN | [03:03] | RW | 0x1 | Feeds the AXI4-Stream output. |
|  |  |  | LANES | [06:04] | RW | 0x2 | 1, 2 or 4 and at most the built lane count; other values use all built lanes. |
| 0x08 | RX_LANE_CFG | Lane map and polarity | MAP0 | [01:00] | RW | 0x0 | Physical lane carrying logical lane 0. |
|  |  |  | MAP1 | [03:02] | RW | 0x1 | Physical lane carrying logical lane 1. |
|  |  |  | MAP2 | [05:04] | RW | 0x2 | Physical lane carrying logical lane 2. |
|  |  |  | MAP3 | [07:06] | RW | 0x3 | Physical lane carrying logical lane 3. |
|  |  |  | INVERT | [11:08] | RW | 0x0 | Per physical data lane: P and N swapped on the board. Inverts the HS bits and swaps the LP pair. |
|  |  |  | CLK_INVERT | [12:12] | RW | 0x0 | Clock lane P and N swapped: swaps its LP pair; the HS sampling is unaffected. |
| 0x0c | RX_LP_SETTLE | HS settle time before a lane is armed | CYCLES | [07:00] | RW | 0xc | Control clock cycles of LP-00 (after the glitch filter) before the sync search may lock. On the PA200T at 125 MHz: 10 to 60 work at 111 Mb/s, 2 to 16 at 420 and 672 Mb/s. |
| 0x10 | RX_TAPS01 | Input delay of physical lanes 0 and 1 | LANE0 | [08:00] | RW | 0xd | Delay taps, loaded when changed: 7-series IDELAYE2 0 to 31 (78 ps), UltraScale+ IDELAYE3 0 to 511. |
|  |  |  | LANE1 | [24:16] | RW | 0xd | Delay taps, loaded when changed: 7-series IDELAYE2 0 to 31 (78 ps), UltraScale+ IDELAYE3 0 to 511. |
| 0x18 | RX_BYTE_CLK | Byte clock frequency | KHZ | [31:00] | RO | 0x0 | Byte clock cycles per millisecond; the lane rate is 8 times the frequency. |
| 0x1c | RX_DPHY_STATE | D-PHY lane states of the physical lanes | LANE0 | [02:00] | RO | 0x0 | 0 wait for stop, 1 stop, 2 HS request, 3 HS, 4 escape. |
|  |  |  | LANE1 | [06:04] | RO | 0x0 | 0 wait for stop, 1 stop, 2 HS request, 3 HS, 4 escape. |
|  |  |  | CLK_HS | [16:16] | RO | 0x0 | The clock lane is not resting in LP-11. |
| 0x20 | RX_FILTER | Packets forwarded to the AXI4-Stream output | VC_EN | [03:00] | RW | 0xf | Per virtual channel: frame starts and long packets pass. Frame checks also use only these channels. |
|  |  |  | DT | [13:08] | RW | 0x0 | Long packets pass when their data type equals DT in the DT_MASK bits. |
|  |  |  | DT_MASK | [21:16] | RW | 0x0 | Zero passes every data type. |
| 0x24 | RX_EXPECT | Frame geometry checks | LINES | [15:00] | RW | 0x0 | Lines per frame, zero disables the check. |
|  |  |  | WC | [31:16] | RW | 0x0 | Word count of every line; zero compares each with the first one of the frame. |
| 0x28 | RX_IRQ_STATUS | Pending interrupt sources, write one to clear | FRAME_START | [00:00] | W1C | 0x0 | Set by the event. |
|  |  |  | FRAME_END | [01:01] | W1C | 0x0 | Set by the event. |
|  |  |  | ECC_ERROR | [02:02] | W1C | 0x0 | Set by the event. |
|  |  |  | CRC_ERROR | [03:03] | W1C | 0x0 | Set by the event. |
|  |  |  | FRAME_ERROR | [04:04] | W1C | 0x0 | Set by the event. |
|  |  |  | LANE_TIMEOUT | [05:05] | W1C | 0x0 | Set by the event. |
|  |  |  | EOT_ABORT | [06:06] | W1C | 0x0 | Set by the event. |
|  |  |  | OVERFLOW | [07:07] | W1C | 0x0 | Set by the event. |
| 0x2c | RX_IRQ_ENABLE | Interrupt sources driving irq | FRAME_START | [00:00] | RW | 0x0 | Enables the source. |
|  |  |  | FRAME_END | [01:01] | RW | 0x0 | Enables the source. |
|  |  |  | ECC_ERROR | [02:02] | RW | 0x0 | Enables the source. |
|  |  |  | CRC_ERROR | [03:03] | RW | 0x0 | Enables the source. |
|  |  |  | FRAME_ERROR | [04:04] | RW | 0x0 | Enables the source. |
|  |  |  | LANE_TIMEOUT | [05:05] | RW | 0x0 | Enables the source. |
|  |  |  | EOT_ABORT | [06:06] | RW | 0x0 | Enables the source. |
|  |  |  | OVERFLOW | [07:07] | RW | 0x0 | Enables the source. |
| 0x48 | RX_FRAME_ERROR | Frame check failures, write one to clear | FS_IN_FRAME | [00:00] | W1C | 0x0 | Frame start before the frame end of the previous frame. |
|  |  |  | FE_NO_FS | [01:01] | W1C | 0x0 | Frame end without a frame start. |
|  |  |  | LINE_COUNT | [02:02] | W1C | 0x0 | Frame end after a line count other than EXPECT.LINES. |
|  |  |  | LINE_LENGTH | [03:03] | W1C | 0x0 | Line with a word count other than EXPECT.WC or the first line of the frame. |
| 0x30 | RX_FRAME | Last frame start | NUMBER | [15:00] | RO | 0x0 | Data field of the frame start packet, zero if the sensor does not count. |
|  |  |  | VC | [17:16] | RO | 0x0 | Virtual channel. |
| 0x34 | RX_FRAME_LINES | Lines of the last checked frame | COUNT | [15:00] | RO | 0x0 | Updated at frame end. |
| 0x38 | RX_LAST_HEADER | Most recent accepted packet header | DT | [05:00] | RO | 0x0 | CSI-2 data type. |
|  |  |  | VC | [07:06] | RO | 0x0 | Virtual channel. |
|  |  |  | WC | [31:16] | RO | 0x0 | Long packet bytes or short packet data. |
| 0x3c | RX_LAST_LONG | Most recent long packet header | DT | [05:00] | RO | 0x0 | CSI-2 data type. |
|  |  |  | VC | [07:06] | RO | 0x0 | Virtual channel. |
|  |  |  | WC | [31:16] | RO | 0x0 | Payload bytes. |
| 0x40 | RX_LAST_SHORT | Most recent line or generic short packet (data types 0x02 to 0x0f) | DT | [05:00] | RO | 0x0 | CSI-2 data type. |
|  |  |  | VC | [07:06] | RO | 0x0 | Virtual channel. |
|  |  |  | DATA | [31:16] | RO | 0x0 | Short packet data field. |
| 0x44 | RX_ECC_BAD | Bytes of the last rejected header | HEADER | [23:00] | RO | 0x0 | {wc hi, wc lo, di}. |
| 0x4c | RX_OVERFLOWS | Events dropped in the byte clock domain | COUNT | [31:00] | RW | 0x0 | Writable, e.g. to clear. |
| 0x50 | RX_FRAMES | Frame start packets | COUNT | [31:00] | RW | 0x0 | Writable, e.g. to clear. |
| 0x54 | RX_FRAME_ENDS | Frame end packets | COUNT | [31:00] | RW | 0x0 | Writable, e.g. to clear. |
| 0x58 | RX_LONG | Long packets | COUNT | [31:00] | RW | 0x0 | Writable, e.g. to clear. |
| 0x5c | RX_SHORT | Short packets | COUNT | [31:00] | RW | 0x0 | Writable, e.g. to clear. |
| 0x60 | RX_ECC_CORRECTED | Headers with one corrected bit | COUNT | [31:00] | RW | 0x0 | Writable, e.g. to clear. |
| 0x64 | RX_ECC_ERRORS | Rejected headers | COUNT | [31:00] | RW | 0x0 | Writable, e.g. to clear. |
| 0x68 | RX_CRC_OK | Long packets with a matching CRC | COUNT | [31:00] | RW | 0x0 | Writable, e.g. to clear. |
| 0x6c | RX_CRC_ERRORS | Long packets with a CRC mismatch | COUNT | [31:00] | RW | 0x0 | Writable, e.g. to clear. |
| 0x70 | RX_LANE_TIMEOUTS | Some lanes locked without the others | COUNT | [31:00] | RW | 0x0 | Writable, e.g. to clear. |
| 0x74 | RX_EOT_ABORTS | Bursts that ended inside a packet | COUNT | [31:00] | RW | 0x0 | Writable, e.g. to clear. |
| 0x78 | RX_FRAME_ERRORS | Frame check failures | COUNT | [31:00] | RW | 0x0 | Writable, e.g. to clear. |
| 0x7c | RX_AXIS_DROPS | Events dropped because the AXI4-Stream FIFO was full | COUNT | [31:00] | RW | 0x0 | Writable, e.g. to clear. |
| 0x80 | RX_HS_BURSTS | HS bursts started on physical lane 0 | COUNT | [31:00] | RW | 0x0 | Writable, e.g. to clear. |
| 0x84 | RX_ESCAPES | Escape mode entries on any data lane | COUNT | [31:00] | RW | 0x0 | Writable, e.g. to clear. |
| 0x88 | RX_AXIS_FRAMES | Frame starts on the AXI4-Stream output | COUNT | [31:00] | RW | 0x0 | Writable, e.g. to clear. |
| 0x8c | RX_AXIS_LINES | Lines (tlast beats) on the AXI4-Stream output | COUNT | [31:00] | RW | 0x0 | Writable, e.g. to clear. |
| 0x90 | RX_AXIS_FRAME_LINES | Lines of the last complete frame on the AXI4-Stream output | COUNT | [15:00] | RO | 0x0 | Updated at the next frame start. |

