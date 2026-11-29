package MipiCsi2RxUsp;

import Vector :: *;

import BlueMipi :: *;
import DphyRxUsp :: *;
import MipiCsi2RxConfig :: *;
import MipiCsi2RxTop :: *;

//UltraScale+ top: HS and LP share the pins (MIPI_DPHY_DCI) through DphyRxUsp, which also switches the HS termination
(* always_ready *)
interface MipiCsi2RxUsp_ifc#(numeric type n);
    (* always_enabled, prefix = "" *)
    method Action                   data_hs((* port = "data_p" *) Bit#(n) p, (* port = "data_n" *) Bit#(n) n);
    (* prefix = "" *)
    interface MipiCsi2RxBus_ifc#(n) bus;
endinterface

(* synthesize, clock_prefix = "", reset_prefix = "", default_clock_osc = "aclk", default_reset = "aresetn" *)
module [Module] mkMipiCsi2RxUsp#(Clock mipi_clk_p, Clock mipi_clk_n)(MipiCsi2RxUsp_ifc#(MipiLanes));
    DphyRxUsp_ifc#(MipiLanes)         i_phy <- mkDphyRxUsp(mipi_clk_p, mipi_clk_n);
    MipiCsi2RxTopCore_ifc#(MipiLanes) i_rx  <- mipi_csi2_rx_top(i_phy.fe);

    //LP levels in, HS enables out, both in aclk
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_lp;
        i_rx.data.lp(i_phy.lp_clk, i_phy.lp_data);
        i_phy.hs_enable(i_rx.data.clk_hs_enable, i_rx.data.hs_enable);
    endrule

    method Action data_hs(p, n);
        i_phy.data(p, n);
    endmethod

    interface bus = i_rx.bus;
endmodule

endpackage
