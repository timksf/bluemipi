package TestCsi2L1;

import Vector :: *;

import TestHelper :: *;
import Csi2Test :: *;

(* synthesize *)
module [Module] mkTestCsi2L1(TestHelper::TestHandler);
    TestHelper::TestHandler i_test <- mkCsi2Test(Vector#(1, Bit#(0))'(replicate(0)));
    return i_test;
endmodule

endpackage
