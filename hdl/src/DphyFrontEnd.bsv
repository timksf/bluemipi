package DphyFrontEnd;

import Vector :: *;

/*
 * The D-PHY HS front end seen by the receiver: deserialized bytes per data lane in the byte clock (lane rate / 8)
 * and an input delay per lane. A front end belongs to one FPGA family (xilinx/series7/DphyRx7); the LP levels
 * reach the receiver separately, because their pins depend on the board (XAPP894 resistor network) or the family
 * (D-PHY capable inputs).
 */
(* always_ready *)
interface DphyFrontEnd_ifc#(numeric type n);
    interface Clock clk_byte;
    interface Reset rst_byte;
    method Vector#(n, Bit#(8)) bytes;                           //byte clock, the first bit on the wire in bit 0
    method Action              load_taps(Vector#(n, UInt#(9)) taps);   //byte clock, input delay per lane
endinterface

endpackage
