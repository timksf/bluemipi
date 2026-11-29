package MipiCsi2Rx;

import BRAMFIFO :: *;
import Clocks :: *;
import Connectable :: *;
import FIFOF :: *;
import Vector :: *;
import AXI4_Stream :: *;

import BlueCSRCore :: *;

import Ctrl :: *;
import Csi2Axis :: *;
import Csi2Rx :: *;
import DphyFrontEnd :: *;
import DphyLp :: *;

/*
 * MIPI CSI-2 receiver for up to n D-PHY data lanes, independent of the FPGA family. A front end (DphyFrontEnd_ifc,
 * e.g. DphyRx7 for 7-series HR banks) delivers deserialized bytes in its byte clock; the LP levels arrive
 * asynchronously through lp. Csi2Core (byte clock) -> SyncBRAMFIFO -> control clock: classify -> frame checks and
 * VC/DT filter -> AXI4-Stream. Every event also leaves on decoded, unfiltered and without backpressure.
 * mkMipiCsi2Rx keeps no software visible state; its register map is mipi_csi2_rx_regs and mipi_csi2_rx is the two
 * connected, as one 256 byte CSR block.
 */
typedef struct {
    Integer  lp_filter;         //LP glitch filter, control clock cycles
    Integer  ms_cycles;         //control clock cycles per millisecond, for the byte clock measurement
    Integer  axis_depth;        //AXI4-Stream FIFO, events
    UInt#(9) taps;              //input delay after reset
    Bool     stats;             //counters and last packet registers in the map
    Bool     debug;             //lane timeout snapshot on data.timeout
} MipiCsi2RxCfg_t;

typedef struct {
    Bool                 enable;
    Bool                 lp_gate;
    Bool                 bit_reverse;
    UInt#(3)             lanes;
    Vector#(4, UInt#(2)) lane_map;      //logical lane l is physical lane lane_map[l]
    Bit#(4)              invert;        //per physical data lane: P and N swapped
    Bool                 clk_invert;
    UInt#(8)             settle;        //LP-00 cycles before a lane is armed
    Vector#(n, UInt#(9)) taps;
    Bool                 axis_en;
    Bit#(4)              vc_en;         //filter: virtual channels
    Bit#(6)              dt;            //filter: long packets with (dt ^ DT) & DT_MASK == 0
    Bit#(6)              dt_mask;
    UInt#(16)            exp_lines;     //frame check: lines per frame, 0 off
    Bit#(16)             exp_wc;        //frame check: line length, 0 compares with the first line
} MipiCsi2RxSettings_t#(numeric type n) deriving(Bits, Eq, FShow);

//one decoded event, classified
typedef struct {
    Bool             header;            //an accepted header: corrected, vc, dt and wc are valid
    Bool             corrected;
    Bit#(2)          vc;
    Bit#(6)          dt;
    Bit#(16)         wc;
    Maybe#(Bool)     crc;               //end of a long packet, CRC matched
    Maybe#(Bit#(24)) ecc_error;         //rejected header bytes
    Bool             lane_timeout;
    Bool             eot_abort;
} Csi2PacketEvent_t deriving(Bits, Eq, FShow);

Csi2PacketEvent_t csi2_no_packet = Csi2PacketEvent_t { header: False, corrected: False, vc: 0, dt: 0, wc: 0, crc: tagged Invalid, ecc_error: tagged Invalid, lane_timeout: False, eot_abort: False };

//strobes, and the lane states as levels
typedef struct {
    Csi2PacketEvent_t           packet;
    Bit#(4)                     frame_error;        //frame start in a frame, frame end without start, line count, line length
    Maybe#(UInt#(16))           frame_lines;        //at the frame end of a checked frame
    Bool                        overflow;           //an event was dropped in the byte clock domain
    Bool                        axis_drop;
    Bool                        axis_frame;
    Bool                        axis_line;
    Maybe#(UInt#(16))           axis_frame_lines;   //lines of the previous frame, at the next frame start
    Maybe#(UInt#(32))           byte_khz;           //once per millisecond
    Bool                        hs_burst;           //physical lane 0 starts an HS burst
    Bool                        escape;
    Vector#(n, DphyLaneState_t) lane_state;
    Bool                        clk_hs;
} MipiCsi2RxEvents_t#(numeric type n) deriving(Bits, Eq, FShow);

typedef Ctrl_ifc#(MipiCsi2RxSettings_t#(n), MipiCsi2RxEvents_t#(n))     MipiCsi2RxCtrl_ifc#(numeric type n);
typedef CtrlRegs_ifc#(MipiCsi2RxSettings_t#(n), MipiCsi2RxEvents_t#(n)) MipiCsi2RxCtrlRegs_ifc#(numeric type n);

typedef struct {
    Csi2CoreCfg_t        core;
    Vector#(n, UInt#(9)) taps;
    Bool                 raw;           //a change starts a raw capture
} MipiByteCfg_t#(numeric type n) deriving(Bits, Eq);

typedef struct {
    UInt#(32) cycles;                   //free-running byte clock count
    UInt#(16) overflows;
} MipiByteStatus_t deriving(Bits, Eq);

(* always_ready *)
interface MipiCsi2RxData_ifc#(numeric type n);
    (* always_enabled *)
    method Action                lp(Bit#(2) clk, Vector#(n, Bit#(2)) data);    //asynchronous LP levels {n, p} per physical lane
    method Vector#(n, Bool)      hs_enable;         //per physical lane in an HS burst: enable the HS termination
    method Bool                  clk_hs_enable;     //the clock lane reads LP-00 (or HS): enable its HS termination
    method Action                capture_raw;       //the next 1024 byte clocks of mapped lane bytes leave as Raw events
    method Maybe#(Csi2Out_t#(n)) decoded;           //every event, one per cycle, no backpressure
    method Maybe#(Csi2Timeout_t#(n)) timeout;       //lane timeout snapshot, only with debug
    interface AXI4_Stream_Wr_Fab#(TMul#(n, 8), 1) axis;
endinterface

interface MipiCsi2Rx_ifc#(numeric type n);
    interface MipiCsi2RxData_ifc#(n) data;
    interface MipiCsi2RxCtrl_ifc#(n) ctrl;
endinterface

module mkMipiCsi2Rx#(MipiCsi2RxCfg_t cfg, DphyFrontEnd_ifc#(n) phy)(MipiCsi2Rx_ifc#(n)) provisos(
    Mul#(n, 8, dw),
    Div#(dw, 8, n),
    Add#(n, a__, 4)
);
    Integer lanes = valueOf(n);

    Clock clk_ctl  <- exposeCurrentClock;
    Reset rst_ctl  <- exposeCurrentReset;
    Clock clk_byte = phy.clk_byte;
    Reset rst_byte = phy.rst_byte;

    //byte clock: packet core, configuration in, events and status out
    Csi2Core_ifc#(n)                   i_core     <- mkCsi2Core(cfg.debug, clocked_by clk_byte, reset_by rst_byte);
    Reg#(MipiByteCfg_t#(n))            rg_cfg_x   <- mkSyncReg(unpack(0), clk_ctl, rst_ctl, clk_byte);
    Reg#(MipiByteStatus_t)             rg_stat_x  <- mkSyncReg(unpack(0), clk_byte, rst_byte, clk_ctl);
    SyncFIFOIfc#(Csi2Out_t#(n))        f_cross    <- mkSyncBRAMFIFO(512, clk_byte, rst_byte, clk_ctl, rst_ctl);
    Vector#(n, SyncBitIfc#(Bit#(1)))   i_armed_x  <- replicateM(mkSyncBit(clk_ctl, rst_ctl, clk_byte));
    Reg#(Maybe#(Vector#(n, UInt#(9)))) rg_taps    <- mkReg(tagged Invalid, clocked_by clk_byte, reset_by rst_byte);
    Reg#(Bool)                         rg_raw_b   <- mkReg(False, clocked_by clk_byte, reset_by rst_byte);
    Reg#(UInt#(32))                    rg_cycles  <- mkReg(0,     clocked_by clk_byte, reset_by rst_byte);
    Reg#(UInt#(16))                    rg_ovf_b   <- mkReg(0,     clocked_by clk_byte, reset_by rst_byte);

    //control clock: settings, LP state, byte clock status
    Reg#(MipiCsi2RxSettings_t#(n))     rg_set     <- mkReg(unpack(0));
    DphyLp_ifc#(n)                     i_lp       <- mkDphyLp(cfg.lp_filter);
    Reg#(Bool)                         rg_raw     <- mkReg(False);
    Reg#(UInt#(32))                    rg_ms      <- mkReg(0);
    Reg#(UInt#(32))                    rg_cyc_ms  <- mkReg(0);
    Reg#(UInt#(16))                    rg_ovf_was <- mkReg(0);
    Reg#(Maybe#(UInt#(32)))            rg_khz     <- mkReg(tagged Invalid);
    Reg#(Bool)                         rg_ovf     <- mkReg(False);

    //stage 1: classify
    RWire#(Csi2Out_t#(n))              w_event    <- mkRWire;
    Reg#(Csi2PacketEvent_t)            rg_pkt     <- mkReg(csi2_no_packet);
    Reg#(Bool)                         rg_vc_on   <- mkReg(False);     //the header's channel is enabled
    Reg#(Bool)                         rg_pass    <- mkReg(False);     //the current long packet passes the filter
    Reg#(Maybe#(Csi2Out_t#(n)))        rg_fwd     <- mkReg(tagged Invalid);

    //stage 2: frame checks and the AXI4-Stream output
    Reg#(Bool)                         rg_frame   <- mkReg(False);     //between frame start and frame end
    Reg#(UInt#(16))                    rg_lines   <- mkReg(0);
    Reg#(Maybe#(Bit#(16)))             rg_line_wc <- mkReg(tagged Invalid);   //first line length of the frame
    Reg#(Bit#(4))                      rg_ferr    <- mkReg(0);
    Reg#(Maybe#(UInt#(16)))            rg_flines  <- mkReg(tagged Invalid);
    FIFOF#(Csi2Out_t#(n))              f_axis     <- mkSizedBRAMFIFOF(cfg.axis_depth);
    RWire#(Csi2Out_t#(n))              w_axis     <- mkRWire;
    Reg#(Bool)                         rg_ax_drop <- mkReg(False);
    Csi2AxisOut_ifc#(n)                i_axis     <- mkCsi2AxisOut(f_axis);
    Reg#(UInt#(16))                    rg_ax_cur  <- mkReg(0);
    Reg#(Maybe#(UInt#(16)))            rg_ax_fl   <- mkReg(tagged Invalid);

    MipiCsi2RxSettings_t#(n) s = rg_set;

    //byte clock side
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_byte;
        MipiByteCfg_t#(n) c     = rg_cfg_x;
        Vector#(n, Bool)  armed = newVector;
        for(Integer l = 0; l < lanes; l = l + 1)
            armed[l] = i_armed_x[l].read == 1;
        i_core.raw(phy.bytes);
        i_core.cfg(c.core);
        i_core.armed(armed);
        rg_cycles <= rg_cycles + 1;
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_byte_taps (rg_taps != tagged Valid rg_cfg_x.taps);
        phy.load_taps(rg_cfg_x.taps);
        rg_taps <= tagged Valid rg_cfg_x.taps;
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_byte_raw (rg_raw_b != rg_cfg_x.raw);
        i_core.capture_raw;
        rg_raw_b <= rg_cfg_x.raw;
    endrule

    rule r_byte_overflow (i_core.overflow);
        rg_ovf_b <= rg_ovf_b + 1;
    endrule

    rule r_cross;
        f_cross.enq(i_core.out.first);
        i_core.out.deq;
    endrule

    //debug: lane timeout snapshots, dropped while one is still crossing
    RWire#(Csi2Timeout_t#(n))          w_snap     <- mkRWire;
    if(cfg.debug) begin
        SyncFIFOIfc#(Csi2Timeout_t#(n)) f_snap <- mkSyncFIFO(2, clk_byte, rst_byte, clk_ctl);

        rule r_snap_cross (i_core.timeout matches tagged Valid .t &&& f_snap.notFull);
            f_snap.enq(t);
        endrule

        rule r_snap;
            w_snap.wset(f_snap.first);
            f_snap.deq;
        endrule
    end

    rule r_byte_status;
        rg_stat_x <= MipiByteStatus_t { cycles: rg_cycles, overflows: rg_ovf_b };
    endrule

    //control clock side
    rule r_cfg;
        rg_cfg_x <= MipiByteCfg_t {
            core: Csi2CoreCfg_t { enable: s.enable, bit_reverse: s.bit_reverse, lp_gate: s.lp_gate, lanes: s.lanes, lane_map: s.lane_map, invert: s.invert },
            taps: s.taps,
            raw:  rg_raw
        };
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_lp;
        i_lp.settle(s.settle);
        for(Integer l = 0; l < lanes; l = l + 1)
            i_armed_x[l].send(pack(i_lp.armed[l]));
    endrule

    //byte clock frequency once per millisecond, a strobe per byte clock overflow
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_status;
        MipiByteStatus_t st   = rg_stat_x;
        Bool             tick = rg_ms == fromInteger(cfg.ms_cycles - 1);
        rg_ms      <= tick ? 0 : rg_ms + 1;
        rg_khz     <= tick ? tagged Valid (st.cycles - rg_cyc_ms) : tagged Invalid;
        rg_cyc_ms  <= tick ? st.cycles : rg_cyc_ms;
        rg_ovf     <= st.overflows != rg_ovf_was;
        rg_ovf_was <= st.overflows;
    endrule

    rule r_drain;
        w_event.wset(f_cross.first);
        f_cross.deq;
    endrule

    //stage 1: an event as strobes and header fields; frame starts and the long packets that pass the filter are forwarded
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_classify;
        Csi2PacketEvent_t p     = csi2_no_packet;
        Bool              pass  = rg_pass;
        Bool              fwd   = False;
        Bool              vc_on = False;
        case(w_event.wget) matches
            tagged Valid (tagged Header .h): begin
                vc_on       = s.vc_en[h.vc] == 1;
                p.header    = True;
                p.corrected = h.corrected;
                p.vc        = h.vc;
                p.dt        = h.dt;
                p.wc        = h.wc;
                if(h.dt >= 'h10) pass = vc_on && ((h.dt ^ s.dt) & s.dt_mask) == 0;
                fwd         = h.dt == 'h00 ? vc_on : (h.dt >= 'h10 && pass);
            end
            tagged Valid (tagged Payload .x):      fwd = rg_pass;
            tagged Valid (tagged LongEnd .ok): begin
                p.crc = tagged Valid ok;
                fwd   = rg_pass;
            end
            tagged Valid (tagged EccError .d):     p.ecc_error    = tagged Valid d;
            tagged Valid (tagged LaneTimeout):     p.lane_timeout = True;
            tagged Valid (tagged EotAbort):        p.eot_abort    = True;
        endcase
        rg_pkt   <= p;
        rg_vc_on <= vc_on;
        rg_pass  <= pass;
        rg_fwd   <= fwd && s.axis_en ? w_event.wget : tagged Invalid;
    endrule

    //stage 2: frame structure of the enabled channels; lines are the long packets that pass the filter
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_frame;
        Csi2PacketEvent_t p    = rg_pkt;
        Bool              fs   = p.header && p.dt == 'h00 && rg_vc_on;
        Bool              fe   = p.header && p.dt == 'h01 && rg_vc_on;
        Bool              line = p.header && p.dt >= 'h10 && rg_pass && rg_frame;
        Bit#(16)          want = s.exp_wc != 0 ? s.exp_wc : fromMaybe(p.wc, rg_line_wc);
        Bool              more = s.exp_lines != 0 && rg_lines != s.exp_lines;
        rg_ferr    <= { pack(line && p.wc != want), pack(fe && rg_frame && more), pack(fe && !rg_frame), pack(fs && rg_frame) };
        rg_flines  <= fe && rg_frame ? tagged Valid rg_lines : tagged Invalid;
        rg_frame   <= fs || (rg_frame && !fe);
        rg_lines   <= fs ? 0 : (line ? rg_lines + 1 : rg_lines);
        rg_line_wc <= fs ? tagged Invalid : (line && !isValid(rg_line_wc) ? tagged Valid p.wc : rg_line_wc);
    endrule

    //stage 2: forwarded events into the AXI4-Stream FIFO, dropped when it is full
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_forward;
        if(rg_fwd matches tagged Valid .x &&& f_axis.notFull) w_axis.wset(x);
        rg_ax_drop <= isValid(rg_fwd) && !f_axis.notFull;
    endrule

    rule r_axis (w_axis.wget matches tagged Valid .x);
        f_axis.enq(x);
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_axis_lines;
        rg_ax_cur <= i_axis.frame_start ? 0 : (i_axis.line_end ? rg_ax_cur + 1 : rg_ax_cur);
        rg_ax_fl  <= i_axis.frame_start ? tagged Valid rg_ax_cur : tagged Invalid;
    endrule

    function Bit#(2) swap(Bool inv, Bit#(2) v) = inv ? { v[0], v[1] } : v;
    function Bool    in_hs(DphyLaneState_t st) = st == LP_HS;

    interface MipiCsi2RxData_ifc data;
        method Action lp(clk, d);
            Vector#(n, Bit#(2)) v = newVector;
            for(Integer l = 0; l < lanes; l = l + 1)
                v[l] = swap(s.invert[l] == 1, d[l]);
            i_lp.lp(swap(s.clk_invert, clk), v);
        endmethod

        method hs_enable     = map(in_hs, i_lp.state);
        method clk_hs_enable = i_lp.clk_levels == 'b00;

        method Action capture_raw;
            rg_raw <= !rg_raw;
        endmethod

        method decoded = w_event.wget;
        method timeout = w_snap.wget;
        interface axis = i_axis.axis;
    endinterface

    interface MipiCsi2RxCtrl_ifc ctrl;
        method Action settings(MipiCsi2RxSettings_t#(n) x);
            rg_set <= x;
        endmethod

        method events = MipiCsi2RxEvents_t {
            packet:           rg_pkt,
            frame_error:      rg_ferr,
            frame_lines:      rg_flines,
            overflow:         rg_ovf,
            axis_drop:        rg_ax_drop,
            axis_frame:       i_axis.frame_start,
            axis_line:        i_axis.line_end,
            axis_frame_lines: rg_ax_fl,
            byte_khz:         rg_khz,
            hs_burst:         i_lp.sot[0],
            escape:           any(id, i_lp.esc),
            lane_state:       i_lp.state,
            clk_hs:           i_lp.clk_hs
        };
    endinterface
endmodule

interface MipiCsi2RxRegs_ifc#(numeric type n);
    interface MipiCsi2RxCtrlRegs_ifc#(n) ctrl;
    method Bool                          irq;
endinterface

/*
 * Register map of mkMipiCsi2Rx, 256 bytes. Controls, lane states, the byte clock, frame check flags and the
 * interrupt are always present; with stats also the event counters and last packet registers (0x30 to 0x44,
 * 0x4c to 0x90), otherwise those offsets read as zero.
 */
module [BlueCSRCtx_t#(32, 32)] mipi_csi2_rx_regs#(UInt#(9) taps, Bool stats)(MipiCsi2RxRegs_ifc#(n)) provisos(
    Add#(n, a__, 4)
);
    Integer lanes = valueOf(n);

    Wire#(MipiCsi2RxEvents_t#(n)) w_ev     <- mkDWire(unpack(0));
    Csi2PacketEvent_t             p        = w_ev.packet;
    Bool                          fs       = p.header && p.dt == 'h00;
    Bool                          fe       = p.header && p.dt == 'h01;
    Bool                          crc_ok   = p.crc == tagged Valid True;
    Bool                          crc_err  = p.crc == tagged Valid False;

    csr_regmap_def("MipiCsi2Rx", "MIPI CSI-2 receiver");

    csr_reg_def('h00, "RX_ID", "Map identity");
                        csr_reg_rc(     'h00, Bit#(32)'('h43534932), 0,                     "ID",          "Identity",       "ASCII CSI2.");

    csr_reg_def('h04, "RX_CTRL", "Receiver controls");
    let rg_enable    <- csr_reg_rw(     'h04, True,                  0,                     "ENABLE",      "Receive",        "Enables sync search and packet decoding.");
    let rg_lp_gate   <- csr_reg_rw(     'h04, True,                  1,                     "LP_GATE",     "LP gating",      "Lanes lock only inside LP-signalled HS bursts, once per burst. Zero searches continuously (HS only, needs a sensor without LP-11 between packets).");
    let rg_reverse   <- csr_reg_rw(     'h04, False,                 2,                     "BIT_REVERSE", "Bit reverse",    "Reverses the bit order of each deserialized byte.");
    let rg_axis_en   <- csr_reg_rw(     'h04, True,                  3,                     "AXIS_EN",     "AXI stream",     "Feeds the AXI4-Stream output.");
    let rg_lanes     <- csr_reg_rw(     'h04, UInt#(3)'(fromInteger(lanes)), 4,             "LANES",       "Active lanes",   "1, 2 or 4 and at most the built lane count; other values use all built lanes.");

    csr_reg_def('h08, "RX_LANE_CFG", "Lane map and polarity");
    Vector#(4, Reg#(UInt#(2))) rg_map = newVector;
    for(Integer l = 0; l < 4; l = l + 1)
        rg_map[l]    <- csr_reg_rw(     'h08, UInt#(2)'(fromInteger(l)), 2 * l,             "MAP" + integerToString(l), "Lane " + integerToString(l) + " source", "Physical lane carrying logical lane " + integerToString(l) + ".");
    let rg_invert    <- csr_reg_rw(     'h08, Bit#(4)'(0),           8,                     "INVERT",      "Data polarity",  "Per physical data lane: P and N swapped on the board. Inverts the HS bits and swaps the LP pair.");
    let rg_clk_inv   <- csr_reg_rw(     'h08, False,                 12,                    "CLK_INVERT",  "Clock polarity", "Clock lane P and N swapped: swaps its LP pair; the HS sampling is unaffected.");

    csr_reg_def('h0c, "RX_LP_SETTLE", "HS settle time before a lane is armed");
    let rg_settle    <- csr_reg_rw(     'h0c, UInt#(8)'(12),         0,                     "CYCLES",      "Settle",         "Control clock cycles of LP-00 (after the glitch filter) before the sync search may lock. On the PA200T at 125 MHz: 10 to 60 work at 111 Mb/s, 2 to 16 at 420 and 672 Mb/s.");

    csr_reg_def('h10, "RX_TAPS01", "Input delay of physical lanes 0 and 1");
    if(lanes > 2)
        csr_reg_def('h14, "RX_TAPS23", "Input delay of physical lanes 2 and 3");
    Vector#(n, Reg#(UInt#(9))) rg_tap = newVector;
    for(Integer l = 0; l < lanes; l = l + 1)
        rg_tap[l]    <- csr_reg_rw(     'h10 + 4 * (l / 2), taps,    16 * (l % 2),          "LANE" + integerToString(l), "Lane " + integerToString(l), "Delay taps, loaded when changed: 7-series IDELAYE2 0 to 31 (78 ps), UltraScale+ IDELAYE3 0 to 511.");

    csr_reg_def('h18, "RX_BYTE_CLK", "Byte clock frequency");
    let rg_khz       <- csr_reg_ro(     'h18, UInt#(32)'(0),         0,                     "KHZ",         "Frequency",      "Byte clock cycles per millisecond; the lane rate is 8 times the frequency.");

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
    let rg_exp_wc    <- csr_reg_rw(     'h24, Bit#(16)'(0),          16,                    "WC",          "Line bytes",     "Word count of every line; zero compares each with the first one of the frame.");

    //interrupt sources: pending bits set by their event, cleared by writing one
    Vector#(8, String) irq_name = cons("FRAME_START", cons("FRAME_END", cons("ECC_ERROR", cons("CRC_ERROR", cons("FRAME_ERROR", cons("LANE_TIMEOUT", cons("EOT_ABORT", cons("OVERFLOW", nil))))))));
    Vector#(8, Bool)   irq_ev   = cons(fs, cons(fe, cons(isValid(p.ecc_error), cons(crc_err, cons(w_ev.frame_error != 0, cons(p.lane_timeout, cons(p.eot_abort, cons(w_ev.overflow || w_ev.axis_drop, nil))))))));

    csr_reg_def('h28, "RX_IRQ_STATUS", "Pending interrupt sources, write one to clear");
    csr_reg_def('h2c, "RX_IRQ_ENABLE", "Interrupt sources driving irq");
    Vector#(8, ReadOnly#(Bool)) rg_pend   = newVector;
    Vector#(8, Reg#(Bool))      rg_irq_en = newVector;
    for(Integer i = 0; i < 8; i = i + 1) begin
        rg_pend[i]   <- csr_reg_w1c(    'h28, False,                 i, irq_ev[i] ? tagged Valid True : tagged Invalid, irq_name[i], irq_name[i], "Set by the event.");
        rg_irq_en[i] <- csr_reg_rw(     'h2c, False,                 i,                     irq_name[i], irq_name[i],    "Enables the source.");
    end

    csr_reg_def('h48, "RX_FRAME_ERROR", "Frame check failures, write one to clear");
    Vector#(4, String) ferr_name = cons("FS_IN_FRAME", cons("FE_NO_FS", cons("LINE_COUNT", cons("LINE_LENGTH", nil))));
    Vector#(4, String) ferr_desc = cons("Frame start before the frame end of the previous frame.", cons("Frame end without a frame start.", cons("Frame end after a line count other than EXPECT.LINES.", cons("Line with a word count other than EXPECT.WC or the first line of the frame.", nil))));
    for(Integer i = 0; i < 4; i = i + 1) begin
        ReadOnly#(Bool) rg_ferr <- csr_reg_w1c('h48, False,          i, w_ev.frame_error[i] == 1 ? tagged Valid True : tagged Invalid, ferr_name[i], ferr_name[i], ferr_desc[i]);
    end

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
                            csr_reg_counter('h58, UInt#(32)'(0),         0, p.header && p.dt >= 'h10, "COUNT", "Long",           "Writable, e.g. to clear.");
        csr_reg_def('h5c, "RX_SHORT", "Short packets");
                            csr_reg_counter('h5c, UInt#(32)'(0),         0, p.header && p.dt < 'h10, "COUNT",  "Short",          "Writable, e.g. to clear.");
        csr_reg_def('h60, "RX_ECC_CORRECTED", "Headers with one corrected bit");
                            csr_reg_counter('h60, UInt#(32)'(0),         0, p.header && p.corrected, "COUNT",  "Corrected",      "Writable, e.g. to clear.");
        csr_reg_def('h64, "RX_ECC_ERRORS", "Rejected headers");
                            csr_reg_counter('h64, UInt#(32)'(0),         0, isValid(p.ecc_error), "COUNT",     "Rejected",       "Writable, e.g. to clear.");
        csr_reg_def('h68, "RX_CRC_OK", "Long packets with a matching CRC");
                            csr_reg_counter('h68, UInt#(32)'(0),         0, crc_ok,             "COUNT",       "CRC good",       "Writable, e.g. to clear.");
        csr_reg_def('h6c, "RX_CRC_ERRORS", "Long packets with a CRC mismatch");
                            csr_reg_counter('h6c, UInt#(32)'(0),         0, crc_err,            "COUNT",       "CRC errors",     "Writable, e.g. to clear.");
        csr_reg_def('h70, "RX_LANE_TIMEOUTS", "Some lanes locked without the others");
                            csr_reg_counter('h70, UInt#(32)'(0),         0, p.lane_timeout,     "COUNT",       "Timeouts",       "Writable, e.g. to clear.");
        csr_reg_def('h74, "RX_EOT_ABORTS", "Bursts that ended inside a packet");
                            csr_reg_counter('h74, UInt#(32)'(0),         0, p.eot_abort,        "COUNT",       "Aborts",         "Writable, e.g. to clear.");
        csr_reg_def('h78, "RX_FRAME_ERRORS", "Frame check failures");
                            csr_reg_counter('h78, UInt#(32)'(0),         0, w_ev.frame_error != 0, "COUNT",    "Frame errors",   "Writable, e.g. to clear.");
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

        //last packet registers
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
            if(p.header && p.dt >= 'h10) begin
                rg_long_dt <= p.dt;
                rg_long_vc <= p.vc;
                rg_long_wc <= p.wc;
            end
            if(p.header && p.dt >= 'h02 && p.dt < 'h10) begin
                rg_short_dt <= p.dt;
                rg_short_vc <= p.vc;
                rg_short_d  <= p.wc;
            end
            if(p.ecc_error matches tagged Valid .d)          rg_ecc_bad  <= d;
            if(w_ev.frame_lines matches tagged Valid .x)      rg_flines   <= x;
            if(w_ev.axis_frame_lines matches tagged Valid .x) rg_ax_frame <= x;
        endrule
    end

    //status levels
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_status;
        if(w_ev.byte_khz matches tagged Valid .k) rg_khz <= k;
        for(Integer l = 0; l < lanes; l = l + 1)
            rg_lstate[l] <= pack(w_ev.lane_state[l]);
        rg_clk_hs <= w_ev.clk_hs;
    endrule

    Vector#(4, UInt#(2)) lane_map = newVector;
    for(Integer l = 0; l < 4; l = l + 1)
        lane_map[l] = rg_map[l];
    Vector#(n, UInt#(9)) tap_set = newVector;
    for(Integer l = 0; l < lanes; l = l + 1)
        tap_set[l] = rg_tap[l];
    Bool irq_line = False;
    for(Integer i = 0; i < 8; i = i + 1)
        if(rg_pend[i] && rg_irq_en[i]) irq_line = True;

    interface MipiCsi2RxCtrlRegs_ifc ctrl;
        method settings = MipiCsi2RxSettings_t {
            enable:      rg_enable,
            lp_gate:     rg_lp_gate,
            bit_reverse: rg_reverse,
            lanes:       rg_lanes,
            lane_map:    lane_map,
            invert:      rg_invert,
            clk_invert:  rg_clk_inv,
            settle:      rg_settle,
            taps:        tap_set,
            axis_en:     rg_axis_en,
            vc_en:       rg_vc_en,
            dt:          rg_dt,
            dt_mask:     rg_dt_mask,
            exp_lines:   rg_exp_lines,
            exp_wc:      rg_exp_wc
        };

        method Action events(MipiCsi2RxEvents_t#(n) e);
            w_ev <= e;
        endmethod
    endinterface

    method irq = irq_line;
endmodule

interface MipiCsi2RxBlock_ifc#(numeric type n);
    interface MipiCsi2RxData_ifc#(n) data;
    method Bool                      irq;
endinterface

//receiver and register map, for a csr_block of 256 bytes
module [BlueCSRCtx_t#(32, 32)] mipi_csi2_rx#(MipiCsi2RxCfg_t cfg, DphyFrontEnd_ifc#(n) phy)(MipiCsi2RxBlock_ifc#(n)) provisos(
    Mul#(n, 8, dw),
    Div#(dw, 8, n),
    Add#(n, a__, 4)
);
    MipiCsi2Rx_ifc#(n)     i_rx   <- liftModule(mkMipiCsi2Rx(cfg, phy));
    MipiCsi2RxRegs_ifc#(n) i_regs <- mipi_csi2_rx_regs(cfg.taps, cfg.stats);

    mkConnection(i_regs.ctrl, i_rx.ctrl);

    interface data = i_rx.data;
    method irq     = i_regs.irq;
endmodule

endpackage
