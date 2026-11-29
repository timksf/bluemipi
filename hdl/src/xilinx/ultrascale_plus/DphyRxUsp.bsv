package DphyRxUsp;

import Clocks :: *;
import DefaultValue :: *;
import Vector :: *;

import BlueXilinx :: *;

import DphyFrontEnd :: *;

/*
 * D-PHY receive front end for n data lanes on UltraScale+ HP banks (I/O standard MIPI_DPHY_DCI, e.g. the Kria camera
 * connectors). Every pair goes through IBUFDS_DPHY, which has the HS receiver and both LP receivers on the same pins:
 * clock lane HSRX_O -> BUFGCE (ISERDESE3 CLK, CLK_B inverted) and BUFGCE_DIV /4 (byte clock, CLKDIV); data lane
 * HSRX_O -> IDELAYE3 (COUNT, VAR_LOAD) -> ISERDESE3 DDR 1:8. The LP levels leave for the receiver's lp method, and its
 * hs_enable and clk_hs_enable switch each HS receiver and its termination. Not yet tested on hardware.
 */
(* always_ready *)
interface DphyRxUsp_ifc#(numeric type n);
    //pads, in the clock-lane pad clock
    (* always_enabled, prefix = "" *)
    method Action              data((* port = "p" *) Bit#(n) p, (* port = "n" *) Bit#(n) n);
    interface DphyFrontEnd_ifc#(n) fe;
    method Bit#(2)             lp_clk;      //asynchronous LP levels {n, p}
    method Vector#(n, Bit#(2)) lp_data;
    (* always_enabled *)
    method Action              hs_enable(Bool clk, Vector#(n, Bool) data);     //current clock, from the receiver
endinterface

module mkDphyRxUsp#(Clock clk_p, Clock clk_n)(DphyRxUsp_ifc#(n));
    Integer lanes = valueOf(n);

    Reset rst_ctl <- exposeCurrentReset;

    //HS enables from the receiver, registered, to the asynchronous HSRX_DISABLE pins
    Reg#(Bool)                       rg_clk_en  <- mkReg(False);
    Reg#(Vector#(n, Bool))           rg_data_en <- mkReg(replicate(False));
    ReadOnly#(Bool)                  i_clk_en   <- mkNullCrossingWire(noClock, rg_clk_en);
    ReadOnly#(Vector#(n, Bool))      i_data_en  <- mkNullCrossingWire(noClock, rg_data_en);

    //clock lane: full-rate clock for the deserializers and the byte clock, both global buffers on the same source
    BUFGCE_Config cfg_bufg = defaultValue;
    cfg_bufg.p_SIM_DEVICE = "ULTRASCALE_PLUS";

    IBUFDS_DPHYClock_ifc             i_clk_buf <- ibufds_dphy_clock(clk_p, clk_n, !i_clk_en);
    Clock                            clk_hs    = i_clk_buf.clk_o;
    BUFGCE_ifc                       i_bufg    <- bufgce(cfg_bufg, True, clocked_by clk_hs, reset_by noReset);
    Clock                            clk_ser   = i_bufg.clk_out;
    Clock                            clk_div   <- bufgce_div_clock(4, clk_hs);
    Reset                            rst_div   <- mkAsyncReset(4, rst_ctl, clk_div);

    //data lanes: the pads arrive in the clock-lane pad clock, the HS output is only a wire into the IDELAYE3
    Vector#(n, Wire#(Bit#(1)))       w_p       <- replicateM(mkDWire(0, clocked_by clk_p, reset_by noReset));
    Vector#(n, Wire#(Bit#(1)))       w_n       <- replicateM(mkDWire(0, clocked_by clk_p, reset_by noReset));
    Vector#(n, IBUFDS_DPHY_ifc)      i_bufs    = newVector;
    Vector#(n, ReadOnly#(Bit#(1)))   i_lanes   = newVector;
    for(Integer l = 0; l < lanes; l = l + 1) begin
        i_bufs[l]  <- ibufds_dphy(w_p[l], w_n[l], !i_data_en._read[l], clocked_by clk_p, reset_by noReset);
        i_lanes[l] <- mkNullCrossingWire(clk_div, i_bufs[l].hs, clocked_by clk_p, reset_by noReset);
    end

    MakeResetIfc                     i_ser_rst <- mkReset(0, True, clk_div, clocked_by clk_div, reset_by rst_div);
    Vector#(n, IDELAYE3_VarLoad_ifc) i_delays  <- replicateM(idelaye3_var_load(clocked_by clk_div, reset_by noReset));
    Vector#(n, ISERDESE3_Ddr8_ifc)   i_serdes  <- replicateM(iserdese3_ddr8(clk_ser, clocked_by clk_div, reset_by i_ser_rst.new_rst));

    Reg#(UInt#(5))                   rg_settle <- mkReg(16, clocked_by clk_div, reset_by rst_div);

    //the deserializers stay in reset for sixteen byte clocks after the byte clock reset is released
    rule r_settle (rg_settle != 0);
        rg_settle <= rg_settle - 1;
        i_ser_rst.assertReset;
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_lanes;
        for(Integer l = 0; l < lanes; l = l + 1) begin
            i_delays[l].i(i_lanes[l]);
            i_serdes[l].d(i_delays[l].o);
        end
    endrule

    function Bit#(8) get_q(ISERDESE3_Ddr8_ifc s) = s.q;
    function Bit#(2) get_lp(IBUFDS_DPHY_ifc b)   = { b.lp_n, b.lp_p };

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
                i_delays[l].load(pack(taps[l]));
        endmethod
    endinterface

    method lp_clk  = { i_clk_buf.lp_n, i_clk_buf.lp_p };
    method lp_data = map(get_lp, i_bufs);

    method Action hs_enable(clk, data);
        rg_clk_en  <= clk;
        rg_data_en <= data;
    endmethod
endmodule

endpackage
