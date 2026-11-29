package TestCsi2RxMin;

import TestHelper :: *;
import TestCsi2Rx :: *;

//csi2_rx_block without statistics
(* synthesize *)
module [Module] mkTestCsi2RxMin(TestHelper::TestHandler);
    TestHelper::TestHandler i_test <- mkTestCsi2RxWith(False);
    return i_test;
endmodule

endpackage
