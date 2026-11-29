package DocMipi;

import BlueCSRCore :: *;
import BlueCSRExport :: *;

import MipiCsi2Rx :: *;

//the full register map (two lanes, statistics on) as Markdown for docs/registers.md
module [BlueCSRCtx_t#(32, 32)] doc_mipi_csi2_rx_regs(MipiCsi2RxRegs_ifc#(2));
    let i_regs <- mipi_csi2_rx_regs(13, True);
    return i_regs;
endmodule

(* synthesize *)
module [Module] mkDocMipi(Empty);
    RegMapDoc_t#(32) doc <- doc_blue_csr_markdown(doc_mipi_csi2_rx_regs);

    rule r_write;
        File fh <- $fopen("registers.md", "w");
        $fwrite(fh, "%s\n", doc.reg_defs);
        $fclose(fh);
        $display("registers.md written");
        $finish(0);
    endrule
endmodule

endpackage
