package MipiCsi2RxTop;

import Vector :: *;
import AXI4_Stream :: *;

import BlueCSRCore :: *;
import BlueCSRAXI4LiteAdapter :: *;
import Axi4Lite :: *;

import BlueMipi :: *;
import MipiCsi2RxConfig :: *;

/*
 * Verilog tops of the receiver, configured by MipiCsi2RxConfig (written by make verilog): registers on AXI4-Lite
 * (256 bytes from address 0), video on AXI4-Stream, both in aclk. mkMipiCsi2RxBytes (here) takes deserialized bytes
 * from any front end; mkMipiCsi2RxS7 (7-series) and mkMipiCsi2RxUsp (UltraScale+) contain one.
 */
(* always_ready *)
interface MipiCsi2RxBus_ifc#(numeric type n);
    interface Axi4LiteSlaveFab_ifc#(32, 32)       csr;
    interface AXI4_Stream_Wr_Fab#(TMul#(n, 8), 1) axis;
    method Bool                                   irq;
endinterface

//LP levels as plain inputs, lane l {n, p} in bits 2l+1:2l, synchronized inside; hs_enable for switchable HS termination
(* always_ready *)
interface MipiCsi2RxLp_ifc#(numeric type n);
    (* always_enabled, prefix = "" *)
    method Action  lp((* port = "lp_clk" *) Bit#(2) clk, (* port = "lp_data" *) Bit#(TMul#(n, 2)) data);
    method Bit#(n) hs_enable;
    method Bool    clk_hs_enable;
endinterface

interface MipiCsi2RxTopCore_ifc#(numeric type n);
    interface MipiCsi2RxData_ifc#(n) data;
    interface MipiCsi2RxBus_ifc#(n)  bus;
endinterface

module [Module] mipi_csi2_rx_top#(DphyFrontEnd_ifc#(n) phy)(MipiCsi2RxTopCore_ifc#(n)) provisos(
    Mul#(n, 8, dw),
    Div#(dw, 8, n),
    Add#(n, a__, 4)
);
    BlueCSRAccess_ifc#(32, 32, 0, MipiCsi2RxBlock_ifc#(n)) i_csrs <- create_blue_csr(mipi_csi2_rx(mipi_cfg, phy), True);
    let                                                     i_axi  <- mkBlueCSRAXI4LiteAdapter(i_csrs.external, 1, 1);
    MipiCsi2RxBlock_ifc#(n)                                 i_rx   = i_csrs.internal;

    interface data = i_rx.data;

    interface MipiCsi2RxBus_ifc bus;
        interface csr  = axi4_lite_slave_fab(i_axi.s_rd, i_axi.s_wr);
        interface axis = i_rx.data.axis;
        method irq     = i_rx.irq;
    endinterface
endmodule

function MipiCsi2RxLp_ifc#(n) mipi_csi2_rx_lp(MipiCsi2RxData_ifc#(n) rx) provisos(Mul#(n, 2, nl));
    return interface MipiCsi2RxLp_ifc;
        method Action lp(clk, data);
            rx.lp(clk, unpack(data));
        endmethod

        method hs_enable     = pack(rx.hs_enable);
        method clk_hs_enable = rx.clk_hs_enable;
    endinterface;
endfunction

(* always_ready *)
interface MipiCsi2RxBytes_ifc#(numeric type n);
    (* always_enabled, prefix = "" *)
    method Action                   bytes((* port = "byte_data" *) Bit#(TMul#(n, 8)) b);    //byte clock, lane l in bits 8l+7:8l, first bit in 8l
    method Bit#(TMul#(n, 9))        taps;                   //byte clock, input delay of lane l in bits 9l+8:9l
    (* prefix = "" *)
    interface MipiCsi2RxLp_ifc#(n)  lp;
    (* prefix = "" *)
    interface MipiCsi2RxBus_ifc#(n) bus;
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

    MipiCsi2RxTopCore_ifc#(MipiLanes) i_rx <- mipi_csi2_rx_top(fe);

    method Action bytes(b);
        w_bytes <= unpack(b);
    endmethod

    method taps   = pack(rg_taps);
    interface lp  = mipi_csi2_rx_lp(i_rx.data);
    interface bus = i_rx.bus;
endmodule

endpackage
