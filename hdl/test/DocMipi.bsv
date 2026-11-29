package DocMipi;

import BlueCSRCore :: *;
import BlueCSRExport :: *;

import Csi2RxRegs :: *;
import TestHelper :: *;

module [BlueCSRCtx_t#(32, 32)] doc_csi2_rx_regs(Csi2RxRegs_ifc#(2));
    let i_regs <- csi2_rx_regs(13, True);
    return i_regs;
endmodule

//the full register map (two lanes, statistics on) as Markdown, make csr_docs copies it to docs/registers.md
module [Module] mkDocMipi(TestHelper::TestHandler);
    RegMapDoc_t#(32) doc     <- doc_blue_csr_markdown(doc_csi2_rx_regs);
    Reg#(Bool)       rg_done <- mkReg(False);

    method Action go;
        File fh <- $fopen("registers.md", "w");
        $fwrite(fh, "%s\n", doc.reg_defs);
        $fclose(fh);
        $display("registers.md written");
        rg_done <= True;
    endmethod

    method done = rg_done;
endmodule

endpackage
