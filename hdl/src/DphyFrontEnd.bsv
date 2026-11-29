package DphyFrontEnd;

import Vector :: *;

/*
 * HS front end of one FPGA family, in the byte clock (lane rate / 8). The LP levels reach the receiver separately,
 * because their pins depend on the board or the family.
 */
(* always_ready *)
interface DphyFrontEnd_ifc#(numeric type n);
    interface Clock clk_byte;
    interface Reset rst_byte;
    method Vector#(n, Bit#(8)) bytes;                                   //first bit on the wire in bit 0
    method Action              load_taps(Vector#(n, UInt#(9)) taps);    //input delay per lane
endinterface

endpackage
