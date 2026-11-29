package TestCsi2L4;

import Vector :: *;

import TestHelper :: *;
import Csi2Test :: *;

(* synthesize *)
module [Module] mkTestCsi2L4(TestHelper::TestHandler);
    TestHelper::TestHandler i_test <- mkCsi2Test(Vector#(4, Bit#(0))'(replicate(0)));
    return i_test;
endmodule

endpackage
