package MipiCsi2RxS7;

import BlueMipi :: *;
import DphyRx7 :: *;
import MipiCsi2RxConfig :: *;
import MipiCsi2RxTop :: *;

//7-series top: HS pins through DphyRx7 (IDELAYCTRL outside), LP levels from separate HSUL_12 pins (XAPP894)
(* always_ready *)
interface MipiCsi2RxS7_ifc#(numeric type n);
    (* always_enabled, prefix = "" *)
    method Action                   data_hs((* port = "data_hs_p" *) Bit#(n) p, (* port = "data_hs_n" *) Bit#(n) n);
    (* prefix = "" *)
    interface MipiCsi2RxLp_ifc#(n)  lp;
    (* prefix = "" *)
    interface MipiCsi2RxBus_ifc#(n) bus;
endinterface

(* synthesize, clock_prefix = "", reset_prefix = "", default_clock_osc = "aclk", default_reset = "aresetn" *)
module [Module] mkMipiCsi2RxS7#(Clock mipi_clk_p, Clock mipi_clk_n)(MipiCsi2RxS7_ifc#(MipiLanes));
    DphyRx7_ifc#(MipiLanes)           i_phy <- mkDphyRx7(mipi_clk_p, mipi_clk_n);
    MipiCsi2RxTopCore_ifc#(MipiLanes) i_rx  <- mipi_csi2_rx_top(i_phy.fe);

    method Action data_hs(p, n);
        i_phy.data(p, n);
    endmethod

    interface lp  = mipi_csi2_rx_lp(i_rx.data);
    interface bus = i_rx.bus;
endmodule

endpackage
