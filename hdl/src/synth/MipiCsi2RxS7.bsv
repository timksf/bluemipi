package MipiCsi2RxS7;

import BlueMipi :: *;
import Csi2RxConfig :: *;
import Csi2RxTop :: *;
import DphyRx7 :: *;

//7-series top, IDELAYCTRL outside, LP levels from separate HSUL_12 pins (XAPP894)
(* always_ready *)
interface MipiCsi2RxS7_ifc#(numeric type n);
    (* always_enabled, prefix = "" *)
    method Action               data_hs((* port = "data_hs_p" *) Bit#(n) p, (* port = "data_hs_n" *) Bit#(n) n);
    (* prefix = "" *)
    interface Csi2RxLp_ifc#(n)  lp;
    (* prefix = "" *)
    interface Csi2RxBus_ifc#(n) bus;
endinterface

(* synthesize, clock_prefix = "", reset_prefix = "", default_clock_osc = "aclk", default_reset = "aresetn" *)
module [Module] mkMipiCsi2RxS7#(Clock mipi_clk_p, Clock mipi_clk_n)(MipiCsi2RxS7_ifc#(MipiLanes));
    DphyRx7_ifc#(MipiLanes)   i_phy <- mkDphyRx7(mipi_clk_p, mipi_clk_n);
    Csi2RxTop_ifc#(MipiLanes) i_rx  <- mkCsi2RxTop(i_phy.fe);

    method Action data_hs(p, n);
        i_phy.data(p, n);
    endmethod

    interface lp  = csi2_rx_lp(i_rx.data);
    interface bus = i_rx.bus;
endmodule

endpackage
