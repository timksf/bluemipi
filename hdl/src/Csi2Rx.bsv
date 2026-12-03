package Csi2Rx;

import BRAMFIFO :: *;
import Clocks :: *;
import FIFOF :: *;
import Vector :: *;
import AXI4_Stream :: *;

import CellIfc :: *;
import sync2 :: *;

import Csi2Axis :: *;
import Csi2Core :: *;
import DphyFrontEnd :: *;
import DphyLp :: *;

typedef struct {
    Integer  lp_filter;         //LP glitch filter, control clock cycles
    Integer  ms_cycles;         //control clock cycles per millisecond, for the byte clock measurement
    Integer  axis_depth;        //AXI4-Stream FIFO, events
    UInt#(9) taps;              //input delay after reset
    Bool     stats;             //counters and last packet registers in the map
    Bool     debug;             //lane timeout snapshot on data.timeout
} Csi2RxCfg_t;

typedef struct {
    Bool                 enable;
    Bool                 lp_gate;
    Bool                 bit_reverse;
    UInt#(3)             lanes;
    Vector#(4, UInt#(2)) lane_map;      //logical lane l is physical lane lane_map[l]
    Bit#(4)              invert;        //per physical data lane, P and N swapped
    Bool                 clk_invert;
    UInt#(8)             settle;        //LP-00 cycles before a lane is armed
    Vector#(n, UInt#(9)) taps;
    Bool                 axis_en;
    Bit#(4)              vc_en;         //filter, virtual channels
    Bit#(6)              dt;            //filter, long packets with (data type ^ dt) & dt_mask == 0
    Bit#(6)              dt_mask;
    UInt#(16)            exp_lines;     //frame check, lines per frame, 0 off
    Bit#(16)             exp_wc;        //frame check, line length, 0 compares with the first line
} Csi2RxSettings_t#(numeric type n) deriving(Bits, Eq, FShow);

//one decoded event, classified
typedef struct {
    Bool             header;            //accepted header, with corrected, vc, dt and wc
    Bool             corrected;
    Bit#(2)          vc;
    Bit#(6)          dt;
    Bit#(16)         wc;
    Maybe#(Bool)     crc;               //end of a long packet, True when the CRC matched
    Maybe#(Bit#(24)) ecc_error;         //rejected header bytes
    Bool             lane_timeout;
    Bool             eot_abort;
} Csi2Strobes_t deriving(Bits, Eq, FShow);

Csi2Strobes_t csi2_no_strobes = Csi2Strobes_t {
    header:       False,
    corrected:    False,
    vc:           0,
    dt:           0,
    wc:           0,
    crc:          tagged Invalid,
    ecc_error:    tagged Invalid,
    lane_timeout: False,
    eot_abort:    False
};

//frame check failures
typedef struct {
    Bool line_length;
    Bool line_count;
    Bool fe_no_fs;
    Bool fs_in_frame;
} Csi2FrameError_t deriving(Bits, Eq, FShow);

//strobes, and the lane states as levels
typedef struct {
    Csi2Strobes_t               packet;
    Csi2FrameError_t            frame_error;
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
} Csi2RxEvents_t#(numeric type n) deriving(Bits, Eq, FShow);

typedef struct {
    Csi2CoreSettings_t   core;
    Vector#(n, UInt#(9)) taps;
    Bool                 raw;   //a change starts a raw capture
} Csi2ByteSettings_t#(numeric type n) deriving(Bits, Eq);

typedef struct {
    UInt#(32) cycles;                   //free-running byte clock count
    UInt#(16) overflows;
} Csi2ByteStatus_t deriving(Bits, Eq);

(* always_ready *)
interface Csi2RxData_ifc#(numeric type n);
    (* always_enabled *)
    method Action                    lp(Bit#(2) clk, Vector#(n, Bit#(2)) data);     //asynchronous LP levels {n, p} per physical lane
    method Vector#(n, Bool)          hs_enable;                                     //per physical lane, in an HS burst or without LP gating
    method Bool                      clk_hs_enable;                                 //the clock lane reads LP-00 or HS
    method Action                    capture_raw;                                   //the next 1024 byte clocks also leave as Raw events
    method Maybe#(Csi2Event_t#(n))   decoded;                                       //every event, no backpressure
    method Maybe#(Csi2Timeout_t#(n)) timeout;                                       //lane timeout snapshot, only with debug
    interface AXI4_Stream_Wr_Fab#(TMul#(n, 8), 1) axis;
endinterface

(* always_ready *)
interface Csi2Rx_ifc#(numeric type n);
    (* always_enabled *)
    method Action                settings(Csi2RxSettings_t#(n) s);      //current configuration
    method Csi2RxEvents_t#(n)    events;                                //single cycle strobes
    interface Csi2RxData_ifc#(n) data;
endinterface

/*
 * CSI-2 receiver for up to n D-PHY data lanes behind a front end, without software visible state (csi2_rx_regs).
 * mkCsi2Core (byte clock) -> SyncBRAMFIFO -> classify -> frame checks, VC/DT filter -> AXI4-Stream (control clock)
 */
module mkCsi2Rx#(Csi2RxCfg_t cfg, DphyFrontEnd_ifc#(n) phy)(Csi2Rx_ifc#(n))
    provisos(
        Mul#(n, 8, dw),
        Div#(dw, 8, n),
        Add#(n, a__, 4)
    );
    Clock clk_ctl  <- exposeCurrentClock;
    Reset rst_ctl  <- exposeCurrentReset;
    Clock clk_byte = phy.clk_byte;
    Reset rst_byte = phy.rst_byte;

    //byte clock, _x registers cross between the clocks
    Csi2Core_ifc#(n)                   i_core        <- mkCsi2Core(cfg.debug, clocked_by clk_byte, reset_by rst_byte);
    Reg#(Csi2ByteSettings_t#(n))       rg_settings_x <- mkSyncReg(unpack(0), clk_ctl, rst_ctl, clk_byte);
    Reg#(Csi2ByteStatus_t)             rg_stat_x     <- mkSyncReg(unpack(0), clk_byte, rst_byte, clk_ctl);
    SyncFIFOIfc#(Csi2Event_t#(n))      f_cross       <- mkSyncBRAMFIFO(512, clk_byte, rst_byte, clk_ctl, rst_ctl);
    Sync2_ifc#(n)                      i_armed_x     <- sync2_from_cc(clk_byte);
    Reg#(Maybe#(Vector#(n, UInt#(9)))) rg_taps       <- mkReg(tagged Invalid, clocked_by clk_byte, reset_by rst_byte);
    Reg#(Bool)                         rg_byte_raw   <- mkReg(False, clocked_by clk_byte, reset_by rst_byte);
    Reg#(UInt#(32))                    rg_cycles     <- mkReg(0,     clocked_by clk_byte, reset_by rst_byte);
    Reg#(UInt#(16))                    rg_byte_ovf   <- mkReg(0,     clocked_by clk_byte, reset_by rst_byte);

    //control clock
    Reg#(Csi2RxSettings_t#(n))         rg_settings   <- mkReg(unpack(0));
    DphyLp_ifc#(n)                     i_lp          <- mkDphyLp(cfg.lp_filter);
    Reg#(Bool)                         rg_raw        <- mkReg(False);
    Reg#(UInt#(32))                    rg_ms         <- mkReg(0);
    Reg#(UInt#(32))                    rg_cyc_ms     <- mkReg(0);
    Reg#(UInt#(16))                    rg_ovf_was    <- mkReg(0);
    Reg#(Maybe#(UInt#(32)))            rg_khz        <- mkReg(tagged Invalid);
    Reg#(Bool)                         rg_ovf        <- mkReg(False);

    //stage 1: classify
    RWire#(Csi2Event_t#(n))            w_event       <- mkRWire;
    Reg#(Csi2Strobes_t)                rg_pkt        <- mkReg(csi2_no_strobes);
    Reg#(Bool)                         rg_vc_on      <- mkReg(False);           //the header's channel is enabled
    Reg#(Bool)                         rg_pass       <- mkReg(False);           //the current long packet passes the filter
    Reg#(Maybe#(Csi2Event_t#(n)))      rg_fwd        <- mkReg(tagged Invalid);

    //stage 2: frame checks and the AXI4-Stream output
    Reg#(Bool)                         rg_frame      <- mkReg(False);           //between frame start and frame end
    Reg#(UInt#(16))                    rg_lines      <- mkReg(0);
    Reg#(Maybe#(Bit#(16)))             rg_line_wc    <- mkReg(tagged Invalid);  //length of the first line
    Reg#(Csi2FrameError_t)             rg_ferr       <- mkReg(unpack(0));
    Reg#(Maybe#(UInt#(16)))            rg_flines     <- mkReg(tagged Invalid);
    FIFOF#(Csi2Event_t#(n))            f_axis        <- mkSizedBRAMFIFOF(cfg.axis_depth);
    RWire#(Csi2Event_t#(n))            w_axis        <- mkRWire;
    Reg#(Bool)                         rg_ax_drop    <- mkReg(False);
    Csi2Axis_ifc#(n)                   i_axis        <- mkCsi2Axis(f_axis);
    Reg#(UInt#(16))                    rg_ax_cur     <- mkReg(0);
    Reg#(Maybe#(UInt#(16)))            rg_ax_fl      <- mkReg(tagged Invalid);

    Csi2RxSettings_t#(n) s = rg_settings;

    //byte clock side
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_byte;
        i_core.raw(phy.bytes);
        i_core.settings(rg_settings_x.core);
        i_core.armed(unpack(i_armed_x.read));
        rg_cycles <= rg_cycles + 1;
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_byte_taps (rg_taps != tagged Valid rg_settings_x.taps);
        phy.load_taps(rg_settings_x.taps);
        rg_taps <= tagged Valid rg_settings_x.taps;
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_byte_raw (rg_byte_raw != rg_settings_x.raw);
        i_core.capture_raw;
        rg_byte_raw <= rg_settings_x.raw;
    endrule

    rule r_byte_overflow (i_core.overflow);
        rg_byte_ovf <= rg_byte_ovf + 1;
    endrule

    rule r_cross;
        f_cross.enq(i_core.out.first);
        i_core.out.deq;
    endrule

    //lane timeout snapshots, dropped while one is still crossing
    RWire#(Csi2Timeout_t#(n)) w_snap <- mkRWire;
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
        rg_stat_x <= Csi2ByteStatus_t {
            cycles:    rg_cycles,
            overflows: rg_byte_ovf
        };
    endrule

    //control clock side
    rule r_settings;
        rg_settings_x <= Csi2ByteSettings_t {
            core: Csi2CoreSettings_t {
                enable:      s.enable,
                bit_reverse: s.bit_reverse,
                lp_gate:     s.lp_gate,
                lanes:       s.lanes,
                lane_map:    s.lane_map,
                invert:      s.invert
            },
            taps: s.taps,
            raw:  rg_raw
        };
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_lp;
        i_lp.settle(s.settle);
        i_armed_x.send(pack(i_lp.armed));
    endrule

    //byte clock frequency once per millisecond, a strobe per byte clock overflow
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_status;
        Csi2ByteStatus_t st   = rg_stat_x;
        Bool             tick = rg_ms == fromInteger(cfg.ms_cycles - 1);
        rg_ms      <= tick ? 0 : rg_ms + 1;
        rg_khz     <= tick ? tagged Valid (st.cycles - rg_cyc_ms) : tagged Invalid;
        if(tick) 
            rg_cyc_ms <= st.cycles;
        rg_ovf     <= st.overflows != rg_ovf_was;
        rg_ovf_was <= st.overflows;
    endrule

    rule r_drain;
        w_event.wset(f_cross.first);
        f_cross.deq;
    endrule

    //stage 1: classify, frame starts and the long packets that pass the filter are forwarded
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_classify;
        Csi2Strobes_t p     = csi2_no_strobes;
        Bool          pass  = rg_pass;
        Bool          fwd   = False;
        Bool          vc_on = False;
        case(w_event.wget) matches
            tagged Valid (tagged Header .h): begin
                Bool is_start = csi2_is_frame_start(h.dt);
                Bool is_long  = csi2_is_long(h.dt);
                Bool dt_match = ((h.dt ^ s.dt) & s.dt_mask) == 0;
                vc_on       = s.vc_en[h.vc] == 1;
                p.header    = True;
                p.corrected = h.corrected;
                p.vc        = h.vc;
                p.dt        = h.dt;
                p.wc        = h.wc;
                if(is_long) pass = vc_on && dt_match;
                fwd         = (is_start && vc_on) || (is_long && pass);
            end
            tagged Valid (tagged Payload .x): begin
                fwd = rg_pass;
            end
            tagged Valid (tagged LongEnd .ok): begin
                p.crc = tagged Valid ok;
                fwd   = rg_pass;
            end
            tagged Valid (tagged EccError .d): p.ecc_error    = tagged Valid d;
            tagged Valid (tagged LaneTimeout): p.lane_timeout = True;
            tagged Valid (tagged EotAbort):    p.eot_abort    = True;
        endcase
        rg_pkt   <= p;
        rg_vc_on <= vc_on;
        rg_pass  <= pass;
        rg_fwd   <= fwd && s.axis_en ? w_event.wget : tagged Invalid;
    endrule

    //stage 2: frame checks of the enabled channels, lines are the long packets that pass the filter
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_frame;
        Csi2Strobes_t p    = rg_pkt;
        Bool          fs   = p.header && rg_vc_on && csi2_is_frame_start(p.dt);
        Bool          fe   = p.header && rg_vc_on && csi2_is_frame_end(p.dt);
        Bool          line = p.header && rg_pass && rg_frame && csi2_is_long(p.dt);

        Bool     frame_end   = fe && rg_frame;
        Bool     fs_in_frame = fs && rg_frame;
        Bool     fe_no_fs    = fe && !rg_frame;
        Bool     bad_count   = s.exp_lines != 0 && rg_lines != s.exp_lines;
        Bit#(16) want_wc     = s.exp_wc != 0 ? s.exp_wc : fromMaybe(p.wc, rg_line_wc);
        Bool     bad_length  = p.wc != want_wc;
        rg_ferr <= Csi2FrameError_t {
            line_length: line && bad_length,
            line_count:  frame_end && bad_count,
            fe_no_fs:    fe_no_fs,
            fs_in_frame: fs_in_frame
        };
        rg_flines <= frame_end ? tagged Valid rg_lines : tagged Invalid;

        if(fs)      rg_frame <= True;
        else if(fe) rg_frame <= False;

        if(fs) begin
            rg_lines   <= 0;
            rg_line_wc <= tagged Invalid;
        end else if(line) begin
            rg_lines   <= rg_lines + 1;
            rg_line_wc <= tagged Valid fromMaybe(p.wc, rg_line_wc);
        end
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
        rg_ax_fl <= i_axis.frame_start ? tagged Valid rg_ax_cur : tagged Invalid;
        if(i_axis.frame_start)   rg_ax_cur <= 0;
        else if(i_axis.line_end) rg_ax_cur <= rg_ax_cur + 1;
    endrule

    //without LP gating the lanes may never leave HS, so their receivers stay on
    Bool free_run = s.enable && !s.lp_gate;

    function Bit#(2) swap(Bool inv, Bit#(2) v) = inv ? { v[0], v[1] } : v;
    function Bool    hs_on(DphyLaneState_t st) = free_run || st == LP_HS;

    method Action settings(x);
        rg_settings <= x;
    endmethod

    method events = Csi2RxEvents_t {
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

    interface Csi2RxData_ifc data;
        method Action lp(clk, d);
            i_lp.lp(swap(s.clk_invert, clk), zipWith(swap, unpack(truncate(s.invert)), d));
        endmethod

        method hs_enable     = map(hs_on, i_lp.state);
        method clk_hs_enable = i_lp.clk_levels == lp_00;

        method Action capture_raw;
            rg_raw <= !rg_raw;
        endmethod

        method decoded = w_event.wget;
        method timeout = w_snap.wget;
        interface axis = i_axis.axis;
    endinterface
endmodule

endpackage
