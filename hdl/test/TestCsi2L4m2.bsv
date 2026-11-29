package TestCsi2L4m2;

import BuildVector :: *;
import Vector :: *;

import TestHelper :: *;
import Csi2Test :: *;

//two of four built lanes: logical 0 on physical 2, logical 1 on physical 0, physical 0 and 2 inverted
(* synthesize *)
module [Module] mkTestCsi2L4m2(TestHelper::TestHandler);
    Vector#(4, UInt#(2))    lane_map = vec(2, 0, 1, 3);
    TestHelper::TestHandler i_test  <- mkCsi2TestWith(Vector#(4, Bit#(0))'(replicate(0)), 2, lane_map, 'b0101, "../../test/data/csi2_L4m2_");
    return i_test;
endmodule

endpackage
