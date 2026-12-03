package Csi2RxRegs;

import Vector :: *;

import BlueCSRCore :: *;

import Csi2Core :: *;
import Csi2Rx :: *;
import DphyFrontEnd :: *;

interface Csi2RxRegs_ifc#(numeric type n);
    method Csi2RxSettings_t#(n) settings;
    method Action               events(Csi2RxEvents_t#(n) e);
    method Bool                 irq;
endinterface

//register map of mkCsi2Rx, 256 bytes, the counters and last packet registers read as zero without stats
module [BlueCSRCtx_t#(32, 32)] csi2_rx_regs#(UInt#(9) taps, Bool stats)(Csi2RxRegs_ifc#(n))
    provisos(
        Add#(n, a__, 4)
    );
    Integer lanes = valueOf(n);

    Wire#(Csi2RxEvents_t#(n)) w_ev     <- mkDWire(unpack(0));
    Csi2Strobes_t             p        = w_ev.packet;
    Csi2FrameError_t          ferr     = w_ev.frame_error;
    Bool                      fs       = p.header && csi2_is_frame_start(p.dt);
    Bool                      fe       = p.header && csi2_is_frame_end(p.dt);
    Bool                      long_p   = p.header && csi2_is_long(p.dt);
    Bool                      short_p  = p.header && !csi2_is_long(p.dt);
    Bool                      other_p  = short_p && !fs && !fe;
    Bool                      fixed    = p.header && p.corrected;
    Bool                      ecc_err  = isValid(p.ecc_error);
    Bool                      crc_ok   = p.crc == tagged Valid True;
    Bool                      crc_err  = p.crc == tagged Valid False;
    Bool                      frm_err  = ferr != unpack(0);
    Bool                      dropped  = w_ev.overflow || w_ev.axis_drop;
    Bool                      lane_to  = p.lane_timeout;
    Bool                      eot_ab   = p.eot_abort;
    Bool                      fs_in_fr = ferr.fs_in_frame;
    Bool                      fe_no_fs = ferr.fe_no_fs;
    Bool                      line_cnt = ferr.line_count;
    Bool                      line_len = ferr.line_length;

    function Maybe#(Bool) set_if(Bool c) = c ? tagged Valid True : tagged Invalid;

    csr_regmap_def("Csi2Rx", "MIPI CSI-2 receiver");

    csr_reg_def('h00, "RX_ID", "Map identity");
                        csr_reg_rc(     'h00, Bit#(32)'('h43534932), 0,                     "ID",          "Identity",       "ASCII CSI2.");

    csr_reg_def('h04, "RX_CTRL", "Receiver controls");
    let rg_enable    <- csr_reg_rw(     'h04, True,                  0,                     "ENABLE",      "Receive",        "Enables sync search and packet decoding.");
    let rg_lp_gate   <- csr_reg_rw(     'h04, True,                  1,                     "LP_GATE",     "LP gating",      "Lanes lock only inside LP-signalled HS bursts, once per burst. Zero searches continuously (HS only, needs a sensor without LP-11 between packets).");
    let rg_reverse   <- csr_reg_rw(     'h04, False,                 2,                     "BIT_REVERSE", "Bit reverse",    "Reverses the bit order of each deserialized byte.");
    let rg_axis_en   <- csr_reg_rw(     'h04, True,                  3,                     "AXIS_EN",     "AXI stream",     "Feeds the AXI4-Stream output.");
    let rg_lanes     <- csr_reg_rw(     'h04, UInt#(3)'(fromInteger(lanes)), 4,             "LANES",       "Active lanes",   "1, 2 or 4 and at most the built lane count. Other values use all built lanes.");

    csr_reg_def('h08, "RX_LANE_CFG", "Lane map and polarity");
    Vector#(4, Reg#(UInt#(2))) rg_map = newVector;
    for(Integer l = 0; l < 4; l = l + 1)
        rg_map[l]    <- csr_reg_rw(     'h08, UInt#(2)'(fromInteger(l)), 2 * l,             "MAP" + integerToString(l), "Lane " + integerToString(l) + " source", "Physical lane carrying logical lane " + integerToString(l) + ".");
    let rg_invert    <- csr_reg_rw(     'h08, Bit#(4)'(0),           8,                     "INVERT",      "Data polarity",  "Per physical data lane: P and N swapped on the board. Inverts the HS bits and swaps the LP pair.");
    let rg_clk_inv   <- csr_reg_rw(     'h08, False,                 12,                    "CLK_INVERT",  "Clock polarity", "Clock lane P and N swapped. Swaps its LP pair, the HS sampling is unaffected.");

    csr_reg_def('h0c, "RX_LP_SETTLE", "HS settle time before a lane is armed");
    let rg_settle    <- csr_reg_rw(     'h0c, UInt#(8)'(12),         0,                     "CYCLES",      "Settle",         "Control clock cycles of LP-00 (after the glitch filter) before the sync search may lock. Keep it shorter than the HS-zero period.");

    csr_reg_def('h10, "RX_TAPS01", "Input delay of physical lanes 0 and 1");
    if(lanes > 2)
        csr_reg_def('h14, "RX_TAPS23", "Input delay of physical lanes 2 and 3");
    Vector#(n, Reg#(UInt#(9))) rg_tap = newVector;
    for(Integer l = 0; l < lanes; l = l + 1)
        rg_tap[l]    <- csr_reg_rw(     'h10 + 4 * (l / 2), taps,    16 * (l % 2),          "LANE" + integerToString(l), "Lane " + integerToString(l), "Delay taps, loaded when changed: 7-series IDELAYE2 0 to 31 (78 ps), UltraScale+ IDELAYE3 0 to 511.");

    csr_reg_def('h18, "RX_BYTE_CLK", "Byte clock frequency");
    let rg_khz       <- csr_reg_ro(     'h18, UInt#(32)'(0),         0,                     "KHZ",         "Frequency",      "Byte clock cycles per millisecond. The lane rate is 8 times the frequency.");

    csr_reg_def('h1c, "RX_DPHY_STATE", "D-PHY lane states of the physical lanes");
    Vector#(n, Reg#(Bit#(3))) rg_lstate = newVector;
    for(Integer l = 0; l < lanes; l = l + 1)
        rg_lstate[l] <- csr_reg_ro(     'h1c, Bit#(3)'(0),           4 * l,                 "LANE" + integerToString(l), "Lane " + integerToString(l), "0 wait for stop, 1 stop, 2 HS request, 3 HS, 4 escape.");
    let rg_clk_hs    <- csr_reg_ro(     'h1c, False,                 16,                    "CLK_HS",      "Clock in HS",    "The clock lane is not resting in LP-11.");

    csr_reg_def('h20, "RX_FILTER", "Packets forwarded to the AXI4-Stream output");
    let rg_vc_en     <- csr_reg_rw(     'h20, Bit#(4)'('hf),         0,                     "VC_EN",       "Channels",       "Per virtual channel: frame starts and long packets pass. Frame checks also use only these channels.");
    let rg_dt        <- csr_reg_rw(     'h20, Bit#(6)'(0),           8,                     "DT",          "Data type",      "Long packets pass when their data type equals DT in the DT_MASK bits.");
    let rg_dt_mask   <- csr_reg_rw(     'h20, Bit#(6)'(0),           16,                    "DT_MASK",     "Type mask",      "Zero passes every data type.");

    csr_reg_def('h24, "RX_EXPECT", "Frame geometry checks");
    let rg_exp_lines <- csr_reg_rw(     'h24, UInt#(16)'(0),         0,                     "LINES",       "Lines",          "Lines per frame, zero disables the check.");
    let rg_exp_wc    <- csr_reg_rw(     'h24, Bit#(16)'(0),          16,                    "WC",          "Line bytes",     "Word count of every line. Zero compares each with the first one of the frame.");

    csr_reg_def('h28, "RX_IRQ_STATUS", "Pending interrupt sources, write one to clear");
    let rg_pend_fs   <- csr_reg_w1c(    'h28, False,                 0, set_if(fs),         "FRAME_START", "FRAME_START",    "Set by the event.");
    let rg_pend_fe   <- csr_reg_w1c(    'h28, False,                 1, set_if(fe),         "FRAME_END",   "FRAME_END",      "Set by the event.");
    let rg_pend_ecc  <- csr_reg_w1c(    'h28, False,                 2, set_if(ecc_err),    "ECC_ERROR",   "ECC_ERROR",      "Set by the event.");
    let rg_pend_crc  <- csr_reg_w1c(    'h28, False,                 3, set_if(crc_err),    "CRC_ERROR",   "CRC_ERROR",      "Set by the event.");
    let rg_pend_frm  <- csr_reg_w1c(    'h28, False,                 4, set_if(frm_err),    "FRAME_ERROR", "FRAME_ERROR",    "Set by the event.");
    let rg_pend_lto  <- csr_reg_w1c(    'h28, False,                 5, set_if(lane_to),    "LANE_TIMEOUT", "LANE_TIMEOUT",  "Set by the event.");
    let rg_pend_eot  <- csr_reg_w1c(    'h28, False,                 6, set_if(eot_ab),     "EOT_ABORT",   "EOT_ABORT",      "Set by the event.");
    let rg_pend_ovf  <- csr_reg_w1c(    'h28, False,                 7, set_if(dropped),    "OVERFLOW",    "OVERFLOW",       "Set by the event.");

    csr_reg_def('h2c, "RX_IRQ_ENABLE", "Interrupt sources driving irq");
    let rg_ien_fs    <- csr_reg_rw(     'h2c, False,                 0,                     "FRAME_START", "FRAME_START",    "Enables the source.");
    let rg_ien_fe    <- csr_reg_rw(     'h2c, False,                 1,                     "FRAME_END",   "FRAME_END",      "Enables the source.");
    let rg_ien_ecc   <- csr_reg_rw(     'h2c, False,                 2,                     "ECC_ERROR",   "ECC_ERROR",      "Enables the source.");
    let rg_ien_crc   <- csr_reg_rw(     'h2c, False,                 3,                     "CRC_ERROR",   "CRC_ERROR",      "Enables the source.");
    let rg_ien_frm   <- csr_reg_rw(     'h2c, False,                 4,                     "FRAME_ERROR", "FRAME_ERROR",    "Enables the source.");
    let rg_ien_lto   <- csr_reg_rw(     'h2c, False,                 5,                     "LANE_TIMEOUT", "LANE_TIMEOUT",  "Enables the source.");
    let rg_ien_eot   <- csr_reg_rw(     'h2c, False,                 6,                     "EOT_ABORT",   "EOT_ABORT",      "Enables the source.");
    let rg_ien_ovf   <- csr_reg_rw(     'h2c, False,                 7,                     "OVERFLOW",    "OVERFLOW",       "Enables the source.");

    csr_reg_def('h48, "RX_FRAME_CHECK", "Frame check failures, write one to clear");
                        csr_reg_w1c(    'h48, False,                 0, set_if(fs_in_fr),   "FS_IN_FRAME", "FS_IN_FRAME",    "Frame start before the frame end of the previous frame.");
                        csr_reg_w1c(    'h48, False,                 1, set_if(fe_no_fs),   "FE_NO_FS",    "FE_NO_FS",       "Frame end without a frame start.");
                        csr_reg_w1c(    'h48, False,                 2, set_if(line_cnt),   "LINE_COUNT",  "LINE_COUNT",     "Frame end after a line count other than EXPECT.LINES.");
                        csr_reg_w1c(    'h48, False,                 3, set_if(line_len),   "LINE_LENGTH", "LINE_LENGTH",    "Line with a word count other than EXPECT.WC or the first line of the frame.");

    if(stats) begin
        csr_reg_def('h30, "RX_FRAME", "Last frame start");
        let rg_fnum      <- csr_reg_ro(     'h30, Bit#(16)'(0),          0,                     "NUMBER",      "Frame number",   "Data field of the frame start packet, zero if the sensor does not count.");
        let rg_fvc       <- csr_reg_ro(     'h30, Bit#(2)'(0),           16,                    "VC",          "Channel",        "Virtual channel.");

        csr_reg_def('h34, "RX_FRAME_LINES", "Lines of the last checked frame");
        let rg_flines    <- csr_reg_ro(     'h34, UInt#(16)'(0),         0,                     "COUNT",       "Lines",          "Updated at frame end.");

        csr_reg_def('h38, "RX_LAST_HEADER", "Most recent accepted packet header");
        let rg_hdr_dt    <- csr_reg_ro(     'h38, Bit#(6)'(0),           0,                     "DT",          "Data type",      "CSI-2 data type.");
        let rg_hdr_vc    <- csr_reg_ro(     'h38, Bit#(2)'(0),           6,                     "VC",          "Channel",        "Virtual channel.");
        let rg_hdr_wc    <- csr_reg_ro(     'h38, Bit#(16)'(0),          16,                    "WC",          "Word count",     "Long packet bytes or short packet data.");

        csr_reg_def('h3c, "RX_LAST_LONG", "Most recent long packet header");
        let rg_long_dt   <- csr_reg_ro(     'h3c, Bit#(6)'(0),           0,                     "DT",          "Data type",      "CSI-2 data type.");
        let rg_long_vc   <- csr_reg_ro(     'h3c, Bit#(2)'(0),           6,                     "VC",          "Channel",        "Virtual channel.");
        let rg_long_wc   <- csr_reg_ro(     'h3c, Bit#(16)'(0),          16,                    "WC",          "Word count",     "Payload bytes.");

        csr_reg_def('h40, "RX_LAST_SHORT", "Most recent line or generic short packet (data types 0x02 to 0x0f)");
        let rg_short_dt  <- csr_reg_ro(     'h40, Bit#(6)'(0),           0,                     "DT",          "Data type",      "CSI-2 data type.");
        let rg_short_vc  <- csr_reg_ro(     'h40, Bit#(2)'(0),           6,                     "VC",          "Channel",        "Virtual channel.");
        let rg_short_d   <- csr_reg_ro(     'h40, Bit#(16)'(0),          16,                    "DATA",        "Data",           "Short packet data field.");

        csr_reg_def('h44, "RX_ECC_BAD", "Bytes of the last rejected header");
        let rg_ecc_bad   <- csr_reg_ro(     'h44, Bit#(24)'(0),          0,                     "HEADER",      "Header",         "{wc hi, wc lo, di}.");

        csr_reg_def('h4c, "RX_OVERFLOWS", "Events dropped in the byte clock domain");
                            csr_reg_counter('h4c, UInt#(32)'(0),         0, w_ev.overflow,      "COUNT",       "Overflows",      "Writable, e.g. to clear.");
        csr_reg_def('h50, "RX_FRAMES", "Frame start packets");
                            csr_reg_counter('h50, UInt#(32)'(0),         0, fs,                 "COUNT",       "Frames",         "Writable, e.g. to clear.");
        csr_reg_def('h54, "RX_FRAME_ENDS", "Frame end packets");
                            csr_reg_counter('h54, UInt#(32)'(0),         0, fe,                 "COUNT",       "Frame ends",     "Writable, e.g. to clear.");
        csr_reg_def('h58, "RX_LONG", "Long packets");
                            csr_reg_counter('h58, UInt#(32)'(0),         0, long_p,             "COUNT",       "Long",           "Writable, e.g. to clear.");
        csr_reg_def('h5c, "RX_SHORT", "Short packets");
                            csr_reg_counter('h5c, UInt#(32)'(0),         0, short_p,            "COUNT",       "Short",          "Writable, e.g. to clear.");
        csr_reg_def('h60, "RX_ECC_CORRECTED", "Headers with one corrected bit");
                            csr_reg_counter('h60, UInt#(32)'(0),         0, fixed,              "COUNT",       "Corrected",      "Writable, e.g. to clear.");
        csr_reg_def('h64, "RX_ECC_ERRORS", "Rejected headers");
                            csr_reg_counter('h64, UInt#(32)'(0),         0, ecc_err,            "COUNT",       "Rejected",       "Writable, e.g. to clear.");
        csr_reg_def('h68, "RX_CRC_OK", "Long packets with a matching CRC");
                            csr_reg_counter('h68, UInt#(32)'(0),         0, crc_ok,             "COUNT",       "CRC good",       "Writable, e.g. to clear.");
        csr_reg_def('h6c, "RX_CRC_ERRORS", "Long packets with a CRC mismatch");
                            csr_reg_counter('h6c, UInt#(32)'(0),         0, crc_err,            "COUNT",       "CRC errors",     "Writable, e.g. to clear.");
        csr_reg_def('h70, "RX_LANE_TIMEOUTS", "Some lanes locked without the others");
                            csr_reg_counter('h70, UInt#(32)'(0),         0, p.lane_timeout,     "COUNT",       "Timeouts",       "Writable, e.g. to clear.");
        csr_reg_def('h74, "RX_EOT_ABORTS", "Bursts that ended inside a packet");
                            csr_reg_counter('h74, UInt#(32)'(0),         0, p.eot_abort,        "COUNT",       "Aborts",         "Writable, e.g. to clear.");
        csr_reg_def('h78, "RX_FRAME_ERRORS", "Frame check failures");
                            csr_reg_counter('h78, UInt#(32)'(0),         0, frm_err,            "COUNT",       "Frame errors",   "Writable, e.g. to clear.");
        csr_reg_def('h7c, "RX_AXIS_DROPS", "Events dropped because the AXI4-Stream FIFO was full");
                            csr_reg_counter('h7c, UInt#(32)'(0),         0, w_ev.axis_drop,     "COUNT",       "Drops",          "Writable, e.g. to clear.");
        csr_reg_def('h80, "RX_HS_BURSTS", "HS bursts started on physical lane 0");
                            csr_reg_counter('h80, UInt#(32)'(0),         0, w_ev.hs_burst,      "COUNT",       "Bursts",         "Writable, e.g. to clear.");
        csr_reg_def('h84, "RX_ESCAPES", "Escape mode entries on any data lane");
                            csr_reg_counter('h84, UInt#(32)'(0),         0, w_ev.escape,        "COUNT",       "Escapes",        "Writable, e.g. to clear.");
        csr_reg_def('h88, "RX_AXIS_FRAMES", "Frame starts on the AXI4-Stream output");
                            csr_reg_counter('h88, UInt#(32)'(0),         0, w_ev.axis_frame,    "COUNT",       "Frames",         "Writable, e.g. to clear.");
        csr_reg_def('h8c, "RX_AXIS_LINES", "Lines (tlast beats) on the AXI4-Stream output");
                            csr_reg_counter('h8c, UInt#(32)'(0),         0, w_ev.axis_line,     "COUNT",       "Lines",          "Writable, e.g. to clear.");
        csr_reg_def('h90, "RX_AXIS_FRAME_LINES", "Lines of the last complete frame on the AXI4-Stream output");
        let rg_ax_frame  <- csr_reg_ro(     'h90, UInt#(16)'(0),         0,                     "COUNT",       "Lines",          "Updated at the next frame start.");

        (* fire_when_enabled, no_implicit_conditions *)
        rule r_last;
            if(fs) begin
                rg_fnum <= p.wc;
                rg_fvc  <= p.vc;
            end
            if(p.header) begin
                rg_hdr_dt <= p.dt;
                rg_hdr_vc <= p.vc;
                rg_hdr_wc <= p.wc;
            end
            if(long_p) begin
                rg_long_dt <= p.dt;
                rg_long_vc <= p.vc;
                rg_long_wc <= p.wc;
            end
            if(other_p) begin
                rg_short_dt <= p.dt;
                rg_short_vc <= p.vc;
                rg_short_d  <= p.wc;
            end
            if(p.ecc_error matches tagged Valid .d)           rg_ecc_bad  <= d;
            if(w_ev.frame_lines matches tagged Valid .x)      rg_flines   <= x;
            if(w_ev.axis_frame_lines matches tagged Valid .x) rg_ax_frame <= x;
        endrule
    end

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_status;
        if(w_ev.byte_khz matches tagged Valid .k) rg_khz <= k;
        writeVReg(rg_lstate, map(pack, w_ev.lane_state));
        rg_clk_hs <= w_ev.clk_hs;
    endrule

    method settings = Csi2RxSettings_t {
        enable:      rg_enable,
        lp_gate:     rg_lp_gate,
        bit_reverse: rg_reverse,
        lanes:       rg_lanes,
        lane_map:    readVReg(rg_map),
        invert:      rg_invert,
        clk_invert:  rg_clk_inv,
        settle:      rg_settle,
        taps:        readVReg(rg_tap),
        axis_en:     rg_axis_en,
        vc_en:       rg_vc_en,
        dt:          rg_dt,
        dt_mask:     rg_dt_mask,
        exp_lines:   rg_exp_lines,
        exp_wc:      rg_exp_wc
    };

    method Action events(e);
        w_ev <= e;
    endmethod

    method irq = (rg_pend_fs && rg_ien_fs) || (rg_pend_fe && rg_ien_fe) || (rg_pend_ecc && rg_ien_ecc) || (rg_pend_crc && rg_ien_crc) || (rg_pend_frm && rg_ien_frm) || (rg_pend_lto && rg_ien_lto) || (rg_pend_eot && rg_ien_eot) || (rg_pend_ovf && rg_ien_ovf);
endmodule

interface Csi2RxBlock_ifc#(numeric type n);
    interface Csi2RxData_ifc#(n) data;
    method Bool                  irq;
endinterface

//receiver and register map, for a csr_block of 256 bytes
module [BlueCSRCtx_t#(32, 32)] csi2_rx_block#(Csi2RxCfg_t cfg, DphyFrontEnd_ifc#(n) phy)(Csi2RxBlock_ifc#(n))
    provisos(
        Mul#(n, 8, dw),
        Div#(dw, 8, n),
        Add#(n, a__, 4)
    );
    Csi2Rx_ifc#(n)     i_rx   <- liftModule(mkCsi2Rx(cfg, phy));
    Csi2RxRegs_ifc#(n) i_regs <- csi2_rx_regs(cfg.taps, cfg.stats);

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_settings;
        i_rx.settings(i_regs.settings);
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_events;
        i_regs.events(i_rx.events);
    endrule

    interface data = i_rx.data;
    method irq     = i_regs.irq;
endmodule

endpackage
