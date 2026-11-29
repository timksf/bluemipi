package DphyRx7;

import Clocks :: *;
import Vector :: *;
import DefaultValue :: *;

import BlueXilinx :: *;

import DphyFrontEnd :: *;

/*
 * D-PHY high-speed receive front end for n data lanes on 7-series HR banks (XAPP894 circuit).
 * clk_p/clk_n -> IBUFDS -> BUFIO (ISERDESE2 CLK/CLKB) and BUFR /4 (byte clock, CLKDIV).
 * Lane pads -> IBUFDS -> IDELAYE2 (VAR_LOAD) -> ISERDESE2 DDR 1:8. The clock lane must run
 * continuously. Everything after the pads is in clk_byte; bytes carry the first received bit in bit 0.
 * The current reset holds the ISERDESE2 in reset, sixteen byte clocks more after it is released. The LP
 * levels come from separate HSUL_12 pins (XAPP894), outside this module. Taps above 31 saturate.
 */
(* always_ready *)
interface DphyRx7_ifc#(numeric type n);
    //pads, in the clock-lane pad clock
    (* always_enabled, prefix = "" *)
    method Action data((* port = "p" *) Bit#(n) p, (* port = "n" *) Bit#(n) n);
    interface DphyFrontEnd_ifc#(n) fe;
endinterface

module mkDphyRx7#(Clock clk_p, Clock clk_n)(DphyRx7_ifc#(n));
    Integer lanes = valueOf(n);

    Reset rst_sys <- exposeCurrentReset;

    IBUFDS_Config cfg_buf = defaultValue;
    cfg_buf.p_DIFF_TERM    = "FALSE";       //the board has 150 ohm shunts
    cfg_buf.p_IBUF_LOW_PWR = "FALSE";

    Clock clk_hs   <- ibufds_clock(cfg_buf, clk_p, clk_n);
    Clock clk_io   <- bufio_clock(clk_hs);
    Clock clk_div  <- bufr_clock("4", clk_hs);
    Reset rst_div  <- mkAsyncReset(4, rst_sys, clk_div);

    //lane pads arrive in the clock-lane pad clock, the buffered levels are only wires into the IDELAYE2
    Vector#(n, Wire#(Bit#(1)))       w_p       <- replicateM(mkDWire(0, clocked_by clk_p, reset_by noReset));
    Vector#(n, Wire#(Bit#(1)))       w_n       <- replicateM(mkDWire(0, clocked_by clk_p, reset_by noReset));
    Vector#(n, ReadOnly#(Bit#(1)))   i_lanes   = newVector;
    for(Integer l = 0; l < lanes; l = l + 1) begin
        ReadOnly#(Bit#(1)) i_pad <- ibufds(cfg_buf, w_p[l], w_n[l], clocked_by clk_p, reset_by noReset);
        i_lanes[l] <- mkNullCrossingWire(clk_div, i_pad, clocked_by clk_p, reset_by noReset);
    end

    MakeResetIfc                     i_ser_rst <- mkReset(0, True, clk_div, clocked_by clk_div, reset_by rst_div);
    Vector#(n, IDELAYE2_VarLoad_ifc) i_delays  <- replicateM(idelaye2_var_load(idelaye2_var_load_cfg, clocked_by clk_div, reset_by noReset));
    Vector#(n, ISERDESE2_Ddr8_ifc)   i_serdes  <- replicateM(iserdese2_ddr8(clk_io, clocked_by clk_div, reset_by i_ser_rst.new_rst));

    Reg#(UInt#(5))                   rg_settle <- mkReg(16, clocked_by clk_div, reset_by rst_div);

    rule r_settle (rg_settle != 0);
        rg_settle <= rg_settle - 1;
        i_ser_rst.assertReset;
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_lanes;
        for(Integer l = 0; l < lanes; l = l + 1) begin
            i_delays[l].i(i_lanes[l]);
            i_serdes[l].ddly(i_delays[l].o);
        end
    endrule

    function Bit#(8) get_q(ISERDESE2_Ddr8_ifc s) = s.q;

    method Action data(p, n);
        for(Integer l = 0; l < lanes; l = l + 1) begin
            w_p[l] <= p[l];
            w_n[l] <= n[l];
        end
    endmethod

    interface DphyFrontEnd_ifc fe;
        interface clk_byte = clk_div;
        interface rst_byte = rst_div;

        method bytes = map(get_q, i_serdes);

        method Action load_taps(taps);
            for(Integer l = 0; l < lanes; l = l + 1)
                i_delays[l].load(taps[l] > 31 ? 31 : truncate(pack(taps[l])));
        endmethod
    endinterface
endmodule

endpackage
