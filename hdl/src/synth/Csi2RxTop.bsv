package Csi2RxTop;

import AXI4_Stream :: *;

import BlueCSRCore :: *;
import BlueCSRAXI4LiteAdapter :: *;
import Axi4Lite :: *;

import BlueMipi :: *;
import Csi2RxConfig :: *;

//registers on AXI4-Lite (256 bytes from address 0) and video on AXI4-Stream, both in aclk
(* always_ready *)
interface Csi2RxBus_ifc#(numeric type n);
    interface Axi4LiteSlaveFab_ifc#(32, 32)       csr;
    interface AXI4_Stream_Wr_Fab#(TMul#(n, 8), 1) axis;
    method Bool                                   irq;
endinterface

//asynchronous LP levels, lane l {n, p} in bits 2l+1:2l, hs_enable for switchable HS termination
(* always_ready *)
interface Csi2RxLp_ifc#(numeric type n);
    (* always_enabled, prefix = "" *)
    method Action  lp((* port = "lp_clk" *) Bit#(2) clk, (* port = "lp_data" *) Bit#(TMul#(n, 2)) data);
    method Bit#(n) hs_enable;
    method Bool    clk_hs_enable;
endinterface

interface Csi2RxTop_ifc#(numeric type n);
    interface Csi2RxData_ifc#(n) data;
    interface Csi2RxBus_ifc#(n)  bus;
endinterface

module [Module] mkCsi2RxTop#(DphyFrontEnd_ifc#(n) phy)(Csi2RxTop_ifc#(n))
    provisos(
        Mul#(n, 8, dw),
        Div#(dw, 8, n),
        Add#(n, a__, 4)
    );
    BlueCSRAccess_ifc#(32, 32, 0, Csi2RxBlock_ifc#(n)) i_csrs <- create_blue_csr(csi2_rx_block(mipi_cfg, phy), True);
    let                                                i_axi  <- mkBlueCSRAXI4LiteAdapter(i_csrs.external, 1, 1);
    Csi2RxBlock_ifc#(n)                                i_rx    = i_csrs.internal;

    interface data = i_rx.data;

    interface Csi2RxBus_ifc bus;
        interface csr  = axi4_lite_slave_fab(i_axi.s_rd, i_axi.s_wr);
        interface axis = i_rx.data.axis;
        method irq     = i_rx.irq;
    endinterface
endmodule

function Csi2RxLp_ifc#(n) csi2_rx_lp(Csi2RxData_ifc#(n) rx)
    provisos(
        Mul#(n, 2, nl)
    );
    return interface Csi2RxLp_ifc;
        method Action lp(clk, data);
            rx.lp(clk, unpack(data));
        endmethod

        method hs_enable     = pack(rx.hs_enable);
        method clk_hs_enable = rx.clk_hs_enable;
    endinterface;
endfunction

endpackage
