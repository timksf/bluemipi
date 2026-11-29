package MipiCsi2RxUsp;

import Vector :: *;

import BlueMipi :: *;
import Csi2RxConfig :: *;
import Csi2RxTop :: *;
import DphyRxUsp :: *;

//UltraScale+ top, HS and LP share the pins (MIPI_DPHY_DCI)
(* always_ready *)
interface MipiCsi2RxUsp_ifc#(numeric type n);
    (* always_enabled, prefix = "" *)
    method Action               data_hs((* port = "data_p" *) Bit#(n) p, (* port = "data_n" *) Bit#(n) n);
    (* prefix = "" *)
    interface Csi2RxBus_ifc#(n) bus;
endinterface

(* synthesize, clock_prefix = "", reset_prefix = "", default_clock_osc = "aclk", default_reset = "aresetn" *)
module [Module] mkMipiCsi2RxUsp#(Clock mipi_clk_p, Clock mipi_clk_n)(MipiCsi2RxUsp_ifc#(MipiLanes));
    DphyRxUsp_ifc#(MipiLanes) i_phy <- mkDphyRxUsp(mipi_clk_p, mipi_clk_n);
    Csi2RxTop_ifc#(MipiLanes) i_rx  <- mkCsi2RxTop(i_phy.fe);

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
