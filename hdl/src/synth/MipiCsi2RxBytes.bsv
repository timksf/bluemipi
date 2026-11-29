package MipiCsi2RxBytes;

import Vector :: *;

import BlueMipi :: *;
import Csi2RxConfig :: *;
import Csi2RxTop :: *;

//takes deserialized bytes from any front end
(* always_ready *)
interface MipiCsi2RxBytes_ifc#(numeric type n);
    (* always_enabled, prefix = "" *)
    method Action               bytes((* port = "byte_data" *) Bit#(TMul#(n, 8)) b);    //byte clock, lane l in bits 8l+7:8l, first bit in 8l
    method Bit#(TMul#(n, 9))    taps;                                                   //byte clock, input delay of lane l in bits 9l+8:9l
    (* prefix = "" *)
    interface Csi2RxLp_ifc#(n)  lp;
    (* prefix = "" *)
    interface Csi2RxBus_ifc#(n) bus;
endinterface

//clock and reset ports carry the argument names
(* synthesize, clock_prefix = "", reset_prefix = "", default_clock_osc = "aclk", default_reset = "aresetn" *)
module [Module] mkMipiCsi2RxBytes#(Clock byte_clk, Reset byte_rst_n)(MipiCsi2RxBytes_ifc#(MipiLanes));
    Wire#(Vector#(MipiLanes, Bit#(8)))    w_bytes <- mkBypassWire(clocked_by byte_clk, reset_by byte_rst_n);
    Reg#(Vector#(MipiLanes, UInt#(9)))    rg_taps <- mkReg(replicate(mipi_cfg.taps), clocked_by byte_clk, reset_by byte_rst_n);

    DphyFrontEnd_ifc#(MipiLanes) fe = interface DphyFrontEnd_ifc;
        interface clk_byte = byte_clk;
        interface rst_byte = byte_rst_n;
        method bytes = w_bytes;
        method Action load_taps(t);
            rg_taps <= t;
        endmethod
    endinterface;

    Csi2RxTop_ifc#(MipiLanes) i_rx <- mkCsi2RxTop(fe);

    method Action bytes(b);
        w_bytes <= unpack(b);
    endmethod

    method taps   = pack(rg_taps);
    interface lp  = csi2_rx_lp(i_rx.data);
    interface bus = i_rx.bus;
endmodule

endpackage
