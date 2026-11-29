package TestMipiCsi2RxMin;

import TestHelper :: *;
import TestMipiCsi2Rx :: *;

//mipi_csi2_rx without statistics
(* synthesize *)
module [Module] mkTestMipiCsi2RxMin(TestHelper::TestHandler);
    TestHelper::TestHandler i_test <- mkTestMipiCsi2RxWith(False);
    return i_test;
endmodule

endpackage
